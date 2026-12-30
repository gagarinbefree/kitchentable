using System.Net;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

[Trait("Category", "Unit")]
public class LinkPreviewTests
{
    [Fact]
    public void Tilda_uses_photos_from_the_linked_section_before_the_site_card()
    {
        var item = LinkPreview.Parse(new Uri("https://gknw.tilda.ws/#rec1923247181"), """
            <meta property="og:image" content="/shared.jpg">
            <div class="t-rec" id="rec1"><img class="t-img" data-original="/other.jpg"></div>
            <div class="r t-rec" id="rec1923247181">
              <img class="t847__img t-img" src="/-/empty/a.jpg" data-original="/a.jpg">
              <img class="t847__img t-img" src="/-/empty/b.jpg" data-original="/b.jpg">
              <img class="t-img" data-original="/a.jpg">
              <div class="t-bgimg" data-original="http://localhost/private"></div>
            </div>
            """);
        Assert.Equal(new[] { "/a.jpg", "/b.jpg", "/shared.jpg" },
            item.Images.Select(image => image.AbsolutePath));
    }

    [Fact]
    public void Tilda_uses_small_cdn_photos_without_rewriting_third_party_urls()
    {
        var item = LinkPreview.Parse(new Uri("https://gknw.tilda.ws/#rec42"), """
            <div class="t-rec" id="rec42">
              <img class="t-img" data-original="https://static.tildacdn.com/tild3465-3964-4264-b332-333430356134/a.jpg">
              <img class="t-img" data-original="https://static.tildacdn.com.example.org/tild123/b.jpg">
            </div>
            """);
        Assert.Equal(new[] {
            "https://thb.tildacdn.com/tild3465-3964-4264-b332-333430356134/-/resize/504x/a.jpg",
            "https://static.tildacdn.com.example.org/tild123/b.jpg"
        }, item.Images.Select(image => image.AbsoluteUri));
    }

    [Theory]
    [InlineData("")]
    [InlineData("#rec404")]
    [InlineData("#other")]
    public void Tilda_without_matching_record_keeps_the_default_cover_and_skips_placeholders(string fragment)
    {
        var item = LinkPreview.Parse(new Uri("https://gknw.tilda.ws/" + fragment), """
            <meta property="og:image" content="/shared.jpg">
            <div class="t-rec" id="other">
              <img src="/logo.png">
              <img class="t-img" src="/-/empty/a.jpg">
              <div class="t-bgimg" data-original="/photo.jpg"></div>
              <div class="t-cover__carrier" data-content-cover-bg="/background.png"></div>
            </div>
            """);
        Assert.Equal(new[] { "/shared.jpg", "/photo.jpg", "/background.png" },
            item.Images.Select(image => image.AbsolutePath));
    }

    [Fact]
    public void Non_tilda_pages_do_not_pick_up_arbitrary_lazy_images()
    {
        var item = LinkPreview.Parse(new Uri("https://tilda.ws.example.org/#rec42"), """
            <div id="rec42" class="t-rec"><img class="t-img" data-original="/logo.png"></div>
            """);
        Assert.Empty(item.Images);
    }

    [Theory]
    [InlineData("127.0.0.1")]
    [InlineData("10.2.3.4")]
    [InlineData("169.254.169.254")]
    [InlineData("192.168.31.84")]
    [InlineData("::1")]
    [InlineData("::ffff:127.0.0.1")]
    [InlineData("fc00::1")]
    [InlineData("2001:db8::1")]
    public void Internal_addresses_are_never_preview_targets(string value) =>
        Assert.False(LinkPreview.Public(IPAddress.Parse(value)));

    [Theory]
    [InlineData("file:///test")]
    [InlineData("https://user:password@example.org")]
    [InlineData("https://example.org:9443/")]
    [InlineData("https://localhost/")]
    public void Only_public_web_urls(string value) => Assert.False(LinkPreview.Allowed(new Uri(value)));

    [Fact]
    public void Falls_back_to_article_cover_when_metadata_is_missing()
    {
        var item = LinkPreview.Parse(new Uri("https://example.org/news/"), """
            <img src="/logo.png">
            <img class="premium-header__image" height="780" loading="lazy"
                 src="cover.jpg" width="1440">
            """);
        Assert.Equal("https://example.org/news/cover.jpg", item.Image?.AbsoluteUri);
    }

    [Fact]
    public void Ignores_ineligible_images_and_resolves_twitter_card()
    {
        var item = LinkPreview.Parse(new Uri("https://example.org/news/"), """
            <meta property="og:image" content="http://localhost/private">
            <meta name="twitter:image" content="/share.jpg">
            <article><img src="data:image/jpeg;base64,abc"></article>
            """);
        Assert.Equal("https://example.org/share.jpg", item.Image?.AbsoluteUri);
    }

    [Fact]
    public async Task Draft_offers_up_to_five_distinct_valid_covers_in_page_priority_order()
    {
        var item = LinkPreview.Parse(new Uri("https://example.org/news/"), """
            <meta property="og:image" content="/first.jpg">
            <meta property="og:image" content="/second.jpg">
            <meta name="twitter:image" content="/first.jpg">
            <article>
              <figure><img src="http://localhost/private"></figure>
              <figure><img src="/broken.jpg"></figure>
              <figure><img src="/copy.jpg"></figure>
              <figure><img data-src="/third.jpg"></figure>
              <figure><img src="/extra.jpg"></figure>
            </article>
            """);
        var calls = new System.Collections.Concurrent.ConcurrentBag<string>();
        var choices = await item.LoadImages((uri, _) =>
        {
            calls.Add(uri.AbsolutePath);
            return Task.FromResult<byte[]>(uri.AbsolutePath switch
            {
                "/first.jpg" or "/copy.jpg" => [255, 216, 255, 1],
                "/second.jpg" => [255, 216, 255, 2],
                "/broken.jpg" => [0],
                "/third.jpg" => [255, 216, 255, 3],
                _ => throw new InvalidOperationException()
            });
        }, CancellationToken.None, choices: true);
        Assert.Equal(5, calls.Count);
        Assert.Equal(new byte[] { 1, 2, 3 }, choices.Select(x => x[^1]));
    }

    [Theory]
    [InlineData("error", 2)]
    [InlineData("invalid", 2)]
    [InlineData("valid", 1)]
    public async Task Uses_lazy_cover_only_if_social_card_fails(string mode, int count)
    {
        var item = LinkPreview.Parse(new Uri("https://example.org/news/"), """
            <meta content="https://cdn.example.org/share.jpg" property="og:image">
            <meta name="twitter:image" content="https://cdn.example.org/share.jpg">
            <img class="premium-header__image" loading="lazy" src="https://cdn.example.org/cover.jpg">
            """);
        var requests = new List<string>();
        byte[] jpeg = [0xff, 0xd8, 0xff, 0xe0];
        var result = await item.LoadImages((uri, _) =>
        {
            requests.Add(uri.AbsolutePath);
            if (uri.AbsolutePath == "/share.jpg")
            {
                if (mode == "error") throw new HttpRequestException();
                if (mode == "invalid") return Task.FromResult("<html>"u8.ToArray());
            }
            return Task.FromResult(jpeg);
        }, CancellationToken.None);
        Assert.Equal(jpeg, Assert.Single(result));
        Assert.Equal(new[] { "/share.jpg", "/cover.jpg" }.Take(count), requests);
    }

    [Fact]
    public void Reads_og_before_html_and_resolves_relative_images()
    {
        var item = LinkPreview.Parse(new Uri("https://example.org/posts/one"), """
            <title>Fallback</title><meta name="description" content="Short">
            <meta content="A &amp; B" property="og:title">
            <meta property='og:image' content='../photo.png'>
            """);
        Assert.Equal("A & B", item.Title);
        Assert.Equal("Short", item.Description);
        Assert.Equal("https://example.org/photo.png", item.Image?.AbsoluteUri);
    }
}
