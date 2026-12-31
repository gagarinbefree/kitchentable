using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using AngleSharp.Dom;
using AngleSharp.Html.Parser;

namespace KitchenTable.Infrastructure;

// The caller supplies only the URL. No cookies, proxy, ambient credentials or persistent preview cache.
public sealed class LinkPreview : IDisposable
{
    private static readonly System.Net.IPNetwork[] Excluded = new[]
    {
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
        "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "192.168.0.0/16",
        "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "224.0.0.0/3",
        "2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20"
    }.Select(s => System.Net.IPNetwork.Parse(s)).ToArray();
    private static readonly System.Net.IPNetwork GlobalV6 = System.Net.IPNetwork.Parse("2000::/3");

    public static bool Public(IPAddress address)
    {
        if (address.IsIPv4MappedToIPv6) address = address.MapToIPv4();
        return (address.AddressFamily == AddressFamily.InterNetwork || GlobalV6.Contains(address))
            && !Excluded.Any(range => range.Contains(address));
    }

    public static bool Allowed(Uri uri) => uri.IsAbsoluteUri && uri.IsDefaultPort &&
        uri.Scheme is "http" or "https" && uri.UserInfo.Length == 0 && !uri.IsLoopback &&
        uri.AbsoluteUri.Length <= 4096 && uri.HostNameType == UriHostNameType.Dns &&
        uri.IdnHost.Contains('.') && !uri.IdnHost.EndsWith('.') &&
        !uri.IdnHost.EndsWith(".local", StringComparison.OrdinalIgnoreCase);

    private static async ValueTask<Stream> Connect(SocketsHttpConnectionContext context, CancellationToken ct)
    {
        var endpoint = context.DnsEndPoint;
        var addresses = await Dns.GetHostAddressesAsync(endpoint.Host, ct);
        if (addresses.Length == 0 || !addresses.All(Public)) throw new HttpRequestException();
        var socket = new Socket(SocketType.Stream, ProtocolType.Tcp);
        try
        {
            // Connect to the checked addresses directly, preserving the original TLS hostname.
            await socket.ConnectAsync(addresses, endpoint.Port, ct);
            return new NetworkStream(socket, ownsSocket: true);
        }
        catch { socket.Dispose(); throw; }
    }

    private readonly HttpClient client = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false, UseProxy = false, UseCookies = false, ConnectCallback = Connect,
        AutomaticDecompression = DecompressionMethods.All, MaxResponseHeadersLength = 32,
        PooledConnectionLifetime = TimeSpan.FromMinutes(1)
    });
    private readonly SemaphoreSlim slots = new(4);
    public void Dispose() { client.Dispose(); slots.Dispose(); }

    private async Task<(Uri Url, byte[] Bytes)> Fetch(Uri url, bool image, CancellationToken ct)
    {
        for (int hop = 0; hop <= 3 && Allowed(url); hop++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.UserAgent.ParseAdd("KitchenTablePreview/1.0");
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct);
            if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308 && response.Headers.Location is { } location)
            {
                var next = new Uri(url, location);
                if (url.Scheme == "https" && next.Scheme != "https") break;
                url = next;
                continue;
            }
            var type = response.Content.Headers.ContentType?.MediaType?.ToLowerInvariant();
            if (!response.IsSuccessStatusCode || (image
                ? type is not ("image/jpeg" or "image/png" or "image/webp")
                : type is not ("text/html" or "application/xhtml+xml"))) break;
            var cap = image ? PreviewCover.MaxSourceBytes : 512 * 1024;
            if (image && response.Content.Headers.ContentLength > cap) break;
            await using var stream = await response.Content.ReadAsStreamAsync(ct);
            var buffer = new byte[image ? cap + 1 : cap];
            int count = await stream.ReadAtLeastAsync(buffer, buffer.Length, false, ct);
            if (image && count > cap) break;
            return (url, buffer[..count]);
        }
        throw new HttpRequestException();
    }

    private const int MaxChoices = 8;

    private static bool IsTilda(Uri page) =>
        page.IdnHost.EndsWith(".tilda.ws", StringComparison.OrdinalIgnoreCase) ||
        page.IdnHost.EndsWith(".tilda.ru", StringComparison.OrdinalIgnoreCase) ||
        page.IdnHost.EndsWith(".tilda.site", StringComparison.OrdinalIgnoreCase);

    private static IEnumerable<string> TildaImages(IParentNode root)
    {
        foreach (var tag in root.QuerySelectorAll("img.t-img, .t-bgimg, [data-content-cover-bg]"))
        {
            var source = tag.GetAttribute("data-original") ?? tag.GetAttribute("data-content-cover-bg")
                ?? tag.GetAttribute("data-src") ?? tag.GetAttribute("src");
            if (string.IsNullOrWhiteSpace(source) || source.Contains("/-/empty/")) continue;
            // Use the CDN thumbnail format used for Tilda's own social cards.
            if (Uri.TryCreate(source, UriKind.Absolute, out var cdn) && Allowed(cdn) &&
                cdn is { Scheme: "https", IdnHost: "static.tildacdn.com", Query: "", Fragment: "" } &&
                Regex.IsMatch(cdn.AbsolutePath, @"^/tild[a-f0-9-]+/[^/]+\.(jpg|jpeg|png|webp)$", RegexOptions.IgnoreCase))
            {
                var name = cdn.AbsolutePath.LastIndexOf('/') + 1;
                yield return "https://thb.tildacdn.com" + cdn.AbsolutePath.Insert(name, "-/resize/504x/");
            }
            else yield return source;
        }
    }

    public sealed record Metadata(string Title, string Description, IReadOnlyList<Uri> Images)
    {
        public Uri? Image => Images.FirstOrDefault();

        public async Task<List<byte[]>> LoadImages(Func<Uri, CancellationToken, Task<byte[]>> fetch,
            CancellationToken ct, bool choices = false, bool largeCovers = true)
        {
            async Task<byte[]?> Read(Uri url)
            {
                if (ct.IsCancellationRequested) return null;
                using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
                if (Images.Count > 1 && (choices || url == Image))
                    attempt.CancelAfter(TimeSpan.FromSeconds(url.IdnHost == "thb.tildacdn.com" ? 4 : 2.5));
                try
                {
                    var data = await fetch(url, attempt.Token);
                    if (data is [0xff, 0xd8, 0xff, ..] or [137, 80, 78, 71, 13, 10, 26, 10, ..] ||
                        (data.Length >= 12 && data.AsSpan(0, 4).SequenceEqual("RIFF"u8) &&
                         data.AsSpan(8, 4).SequenceEqual("WEBP"u8)))
                        return await PreviewCover.Prepare(data, largeCovers, attempt.Token);
                }
                catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException or UriFormatException) { }
                return null;
            }

            // Legacy callers only need the first usable cover. Drafts may request
            // alternatives, with at most two downloads at once per preview.
            var result = new List<byte[]>();
            foreach (var batch in Images.Take(choices ? MaxChoices : 2).Chunk(choices ? 2 : 1))
            {
                if (ct.IsCancellationRequested) break;
                foreach (var bytes in await Task.WhenAll(batch.Select(Read)))
                {
                    if (bytes == null || result.Any(other => other.AsSpan().SequenceEqual(bytes))) continue;
                    result.Add(bytes);
                    if (!choices) return result;
                }
            }
            return result;
        }
    }

    public static Metadata Parse(Uri page, string html)
    {
        using var doc = new HtmlParser().ParseDocument(html);
        string? Meta(string key) => doc.QuerySelector($"meta[property='{key}'],meta[name='{key}']")?.GetAttribute("content");
        static string Short(string? text, int limit)
        {
            var clean = Regex.Replace(text ?? "", @"\s+", " ").Trim();
            return clean[..Math.Min(clean.Length, limit)];
        }
        // A site's social card may be missing, blocked or larger than the preview budget.
        // Consider article covers only, never arbitrary page logos or tracking pixels.
        // Habr puts the author avatar and recommendations inside the article wrapper.
        var body = page.IdnHost is "habr.com" or "www.habr.com" ? doc.QuerySelector(".article-body") : null;
        IParentNode content = body ?? (IParentNode)doc;
        const string featured = "img.premium-header__image, img[itemprop='image']";
        var figures = body == null ? "article figure img, main figure img, article img[width]" : "figure img, img[width]";
        var cover = content.QuerySelector(featured) ?? content.QuerySelector(figures);
        string?[] candidates = [
            Meta("og:image:secure_url"), Meta("og:image"), Meta("og:image:url"),
            Meta("twitter:image"), Meta("twitter:image:src"),
            doc.QuerySelector("link[rel='image_src']")?.GetAttribute("href"),
            cover?.GetAttribute("data-src"), cover?.GetAttribute("src")
        ];
        // Keep the existing default and fallback first. More than one tag
        // can match the same source, for example several article figures.
        IEnumerable<string?> Additional()
        {
            foreach (var tag in doc.QuerySelectorAll("meta[property^='og:image'], meta[name^='twitter:image'], " +
                "meta[property^='twitter:image'], meta[name^='og:image']"))
            {
                if ((tag.GetAttribute("property") ?? tag.GetAttribute("name")) is
                    "og:image" or "og:image:secure_url" or "og:image:url" or "twitter:image" or "twitter:image:src")
                    yield return tag.GetAttribute("content");
            }
            foreach (var img in content.QuerySelectorAll(featured + ", " + figures))
            {
                yield return img.GetAttribute("data-src");
                yield return img.GetAttribute("src");
            }
        }
        IEnumerable<string?> sources = candidates.Concat(Additional());
        if (IsTilda(page))
        {
            if (Regex.IsMatch(page.Fragment, @"^#rec[0-9]{1,20}$") &&
                doc.GetElementById(page.Fragment[1..]) is { } section)
                sources = TildaImages(section).Concat(sources);
            else
                sources = sources.Concat(TildaImages(doc));
        }
        var images = new List<Uri>(MaxChoices);
        foreach (var candidate in sources)
        {
            if (string.IsNullOrWhiteSpace(candidate) || !Uri.TryCreate(page, candidate.Trim(), out var url)
                || !Allowed(url) || url == page || images.Contains(url)) continue;
            images.Add(url);
            if (images.Count == MaxChoices) break;
        }
        return new(Short(Meta("og:title") ?? doc.Title, 160),
            Short(Meta("og:description") ?? Meta("description"), 300),
            images);
    }

    public async Task<IResult> Preview(HttpRequest request, CancellationToken ct)
    {
        if (request.ContentLength is > 8192) return Results.BadRequest();
        var body = new byte[8193];
        int length = await request.Body.ReadAtLeastAsync(body, body.Length, false, ct);
        if (length == body.Length || !Uri.TryCreate(Encoding.UTF8.GetString(body, 0, length), UriKind.Absolute, out var url)
            || !Allowed(url)) return Results.BadRequest();
        if (!slots.Wait(0)) return Results.StatusCode(429);
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var choices = request.Query["choices"] == "1";
        limit.CancelAfter(TimeSpan.FromSeconds(choices || IsTilda(url) ? 10 : 5));
        try
        {
            var page = await Fetch(url, false, limit.Token);
            var target = IsTilda(url) && IsTilda(page.Url) && page.Url.Fragment.Length == 0
                ? new UriBuilder(page.Url) { Fragment = url.Fragment }.Uri : page.Url;
            var parsed = Parse(target, Encoding.UTF8.GetString(page.Bytes));
            // Older clients ignore covers over 192 KiB.
            var largeCovers = request.Query["coverKiB"] == "300";
            var images = await parsed.LoadImages(async (uri, token) => (await Fetch(uri, true, token)).Bytes,
                limit.Token, choices, largeCovers);
            var image = images.FirstOrDefault();
            if (!choices) return Results.Ok(new { title = parsed.Title, description = parsed.Description, image });
            return Results.Ok(new { title = parsed.Title, description = parsed.Description, image, alternatives = images.Skip(1) });
        }
        catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException or UriFormatException)
        {
            return Results.NoContent();
        }
        finally { slots.Release(); }
    }
}
