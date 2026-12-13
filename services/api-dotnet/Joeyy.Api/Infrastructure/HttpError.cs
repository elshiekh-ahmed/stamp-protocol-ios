namespace Joeyy.Api.Infrastructure;

/// <summary>An error whose message is safe to show to the app. Mirrors HttpError in services/api/support.mjs.</summary>
public sealed class HttpError(int status, string message) : Exception(message)
{
    public int Status { get; } = status;
}

/// <summary>
/// An error the client reads as { error: code, message } (the website's routes also repeat the code as code).
/// Mirrors ApiError in services/api/src/errors.ts.
/// </summary>
public sealed class ApiError(int status, string code, string message) : Exception(message)
{
    public int Status { get; } = status;
    public string Code { get; } = code;

    public static ApiError Invalid(string code, string message) => new(400, code, message);
    public static ApiError NotFound(string message) => new(404, "notFound", message);
}

/// <summary>The request body was missing, too large, malformed, or of the wrong type.</summary>
public sealed class BodyError(int status) : Exception("The request body couldn't be read.")
{
    public int Status { get; } = status;
}

/// <summary>A configuration problem found before startup. The message names the setting, never its value.</summary>
public sealed class ConfigurationException(string message) : Exception(message);
