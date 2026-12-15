using Azure.Communication.Email;
using Azure.Identity;

namespace Joeyy.Api.SignIn;

/// <summary>Delivers a one-time sign-in code. Mirrors CodeSender in services/api/src/senders.ts.</summary>
public interface ICodeSender
{
    /// <summary>Where codes go, for the startup log. Never an address.</summary>
    string Label { get; }

    /// <summary>Throws when the provider refuses or can't be reached.</summary>
    Task SendCode(string to, string code, CancellationToken cancellationToken = default);
}

/// <summary>The email's words, the same as the Node API's.</summary>
public static class SignInEmail
{
    public const string Subject = "Your JOEYY sign-in code";

    public static string Text(string code) =>
        $"Your JOEYY sign-in code is {code}.\n\nIt expires in 10 minutes. If you didn't ask for it, you can ignore this email. JOEYY will never ask you for this code.";

    public static string Html(string code) =>
        $"<p>Your JOEYY sign-in code is</p><p style=\"font-size:28px;font-weight:600;letter-spacing:4px\">{code}</p>" +
        "<p>It expires in 10 minutes. If you didn't ask for it, you can ignore this email. JOEYY will never ask you for this code.</p>";
}

/// <summary>
/// Azure Communication Services Email, signed in with the app's managed identity (DefaultAzureCredential) like the
/// database and Blob Storage, so there is no access key. Returns once Azure has accepted the email; delivery finishes
/// in the background, so sign-in doesn't wait for it.
/// </summary>
public sealed class AzureEmailSender(string endpoint, string from) : ICodeSender
{
    private readonly EmailClient client = new(new Uri(endpoint), new DefaultAzureCredential());

    public string Label { get; } = $"Azure Communication Services Email ({new Uri(endpoint).Host})";

    public async Task SendCode(string to, string code, CancellationToken cancellationToken = default)
    {
        var message = new EmailMessage(from, to, new EmailContent(SignInEmail.Subject)
        {
            PlainText = SignInEmail.Text(code),
            Html = SignInEmail.Html(code),
        });
        await client.SendAsync(Azure.WaitUntil.Started, message, cancellationToken);
    }
}

/// <summary>AUTH_MODE=dev without Azure: writes the code to the log instead of sending it.</summary>
public sealed class LogCodeSender(ILogger<LogCodeSender> log) : ICodeSender
{
    public string Label => "server log (dev email)";

    public Task SendCode(string to, string code, CancellationToken cancellationToken = default)
    {
        log.LogWarning("[dev email to {To}] JOEYY sign-in code {Code}", to, code);
        return Task.CompletedTask;
    }
}
