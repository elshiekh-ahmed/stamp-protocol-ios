namespace Joeyy.Api.Infrastructure;

/// <summary>
/// The ready-made shapes a business can punch into its card. The same list as PunchShape in the app, validation.ts and
/// migration 0011, all copies of shared/card-options.json (checked by .github/scripts/shared-lists.mjs). A shape is only
/// ever added: an older app shows one it doesn't know as a bean.
/// </summary>
public static class PunchShapes
{
    public const string Bean = "bean";
    public static readonly string[] All = [Bean, "book", "bread", "cup", "flower", "paw", "scissors", "star", "heart", "leaf"];

    /// <summary>Whether the reward at the end of the card is a drink rather than a gift.</summary>
    public static bool IsDrink(string shape) => shape is Bean or "cup";
}
