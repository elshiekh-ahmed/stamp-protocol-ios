using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Joeyy.Api.Web;

// Response shapes: apps/web/src/api/types.ts. Absent values are left out, as in the Node API.

public sealed record WebIdentity(string Kind, string? Method = null, string? MaskedPhone = null, string? MaskedEmail = null, string? DisplayName = null);

public sealed record WebBusiness(Guid Id, string Name, string Location);

public sealed record WebProgram(Guid VersionId, int Version, int RequiredPunches, string RewardDescription, JsonObject Theme, int? MinMinutesBetweenStamps);

public sealed record WebCard(Guid CardId, int Punches, int RequiredPunches, string Status);

public sealed record WebReward(Guid RewardId, string RewardDescription, string EarnedAt);

public sealed record WebCardState(WebBusiness Business, WebProgram Program, WebCard Card, List<WebReward> RewardsAvailable, List<string> RecentVisits)
{
    /// <summary>Set when Wallet keeps one of the diner's passes for this card updated.</summary>
    public WebWalletStatus? WalletPass { get; set; }
}

public sealed record WebRedemption(Guid RewardId, string RewardDescription, string RedeemedAt, string Code, Guid IntentId);

public sealed record WebRedeemIntent(Guid IntentId, Guid RewardId, Guid BusinessId, string ExpiresAt);

public sealed record WebTapResult(string Outcome)
{
    public WebBusiness? Business { get; init; }
    public WebCardState? State { get; init; }
    /// <summary>On a replay: this browser's own stamp, from the same link.</summary>
    public bool? AlreadyStamped { get; init; }
    public bool? StartedNewCard { get; init; }
    /// <summary>On tagNotActive: the stand is fine, but the owner paused their card.</summary>
    public bool? Paused { get; init; }
    public WebReward? Reward { get; init; }
    public WebRedemption? Redemption { get; init; }
    public string? NextStampAt { get; init; }
    public WebIdentity? Identity { get; init; }
}

public static class WebJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    public static IResult Send(object value, int status = 200) => Results.Json(value, Options, statusCode: status);

    /// <summary>JavaScript's Date.toISOString().</summary>
    public static string Iso(DateTimeOffset value) => value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
}
