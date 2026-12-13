using System.Text.Json.Nodes;
using Joeyy.Api.Images;

namespace Joeyy.Api.Web;

/// <summary>
/// Swaps a card theme's coverKey for a fresh coverURL. Runs after the tap's transaction: a card without its photo
/// is fine, but a storage problem must never cost a diner their stamp. Saved tap answers hold the key, so a retry
/// gets a fresh link.
/// </summary>
public sealed class CoverLinks(IImageStore images, ILogger log)
{
    public async Task Sign(JsonObject? theme)
    {
        if (theme is null || !theme.Remove("coverKey", out var key) || key is null) return;
        try { theme["coverURL"] = await images.Url(key.GetValue<string>()); }
        catch (Exception error) { log.LogError(error, "Cover link failed; the card was sent without its photo."); }
    }

    /// <summary>All at once, so a storage outage delays a page by one timeout, not one per card.</summary>
    public Task Sign(IEnumerable<WebCardState> states) => Task.WhenAll(states.Select(state => Sign(state.Program.Theme)));
}
