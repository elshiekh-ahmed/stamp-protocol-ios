using System.Diagnostics.CodeAnalysis;

namespace Joeyy.Api.Identity;

/// <summary>A company that proves who someone is by signing an ID token.</summary>
public enum IdentityProvider
{
    Apple,
    Google,
}

/// <summary>
/// Checks the ID token the app gets from Apple or Google. This is the first half of sign-in: it says who the person
/// is. Finding or creating their account and issuing our own tokens is the caller's job. Provider tokens are for
/// signing in only; never accept them on other routes.
/// </summary>
public interface IIdTokenVerifier
{
    /// <summary>Whether this provider has at least one client ID configured, so it can be offered to people.</summary>
    bool IsConfigured(IdentityProvider provider);

    /// <param name="provider">Who should have signed the token.</param>
    /// <param name="idToken">The token exactly as the app sent it. Treated as untrusted.</param>
    /// <param name="nonce">The raw random value the app made for this sign-in attempt (not its hash).</param>
    /// <param name="cancellationToken">Cancelling throws; it is never reported as a bad token.</param>
    Task<IdTokenResult> VerifyAsync(IdentityProvider provider, string idToken, string nonce, CancellationToken cancellationToken = default);
}

/// <summary>Who the provider says signed in.</summary>
/// <param name="Provider">The provider that signed the token.</param>
/// <param name="ProviderUserId">The provider's permanent ID for this person (the token's <c>sub</c>).</param>
/// <param name="Email">Lowercased, and set only when the provider has verified it.</param>
/// <param name="WorkspaceAccount">The account belongs to a Google Workspace organization (the token's <c>hd</c>).</param>
public sealed record VerifiedIdentity(IdentityProvider Provider, string ProviderUserId, string? Email, bool WorkspaceAccount = false)
{
    /// <summary>
    /// The account's key, as stored in <c>customers.subject</c> and <c>business_owners.subject</c>. Existing accounts
    /// are found by this exact text, so changing it would sign everyone in to a new, empty account.
    /// </summary>
    public string Subject => Provider switch
    {
        IdentityProvider.Apple => $"apple:{ProviderUserId}",
        IdentityProvider.Google => $"google:{ProviderUserId}",
        _ => throw new InvalidOperationException("Unknown identity provider."),
    };

    /// <summary>
    /// <see cref="Email"/>, when the provider itself runs that mailbox, so whoever signed in owns the address today.
    /// For Google that is a Gmail address or a Google Workspace one, as Google's own guidance says; for any other
    /// address Google only knows that it was checked once.
    /// </summary>
    public string? OwnedEmail => Provider == IdentityProvider.Google && Email is not null && (WorkspaceAccount || IsGmail(Email)) ? Email : null;

    public static bool IsGmail(string email) => email.EndsWith("@gmail.com", StringComparison.Ordinal);

    /// <summary>Keeps the person's ID and email out of logs that print the whole object.</summary>
    public override string ToString() => $"{nameof(VerifiedIdentity)} {{ Provider = {Provider} }}";
}

public enum IdTokenFailure
{
    /// <summary>No client ID is set for this provider, so it is switched off.</summary>
    NotConfigured,

    /// <summary>The token is forged, expired, too old, for another app, or for another sign-in attempt.</summary>
    InvalidToken,

    /// <summary>The provider's public keys couldn't be downloaded, so nothing can be said about the token.</summary>
    KeysUnavailable,
}

/// <summary>Either the verified person or the reason there isn't one. Don't show the reason to the client.</summary>
public sealed class IdTokenResult
{
    private IdTokenResult(VerifiedIdentity? identity, IdTokenFailure? failure) => (Identity, Failure) = (identity, failure);

    public VerifiedIdentity? Identity { get; }
    public IdTokenFailure? Failure { get; }

    [MemberNotNullWhen(true, nameof(Identity))]
    [MemberNotNullWhen(false, nameof(Failure))]
    public bool Succeeded => Identity is not null;

    public static IdTokenResult Success(VerifiedIdentity identity) => new(identity, null);
    public static IdTokenResult Fail(IdTokenFailure failure) => new(null, failure);
}
