using System.Net;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

[Trait("Category", "Unit")]
public class LinkPreviewTests
{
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
