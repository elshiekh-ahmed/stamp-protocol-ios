namespace Joeyy.Api.Infrastructure;

/// <summary>An error whose message is safe to show to the app. Mirrors HttpError in services/api/support.mjs.</summary>
public sealed class HttpError(int status, string message) : Exception(message)
{
    public int Status { get; } = status;

    /// <summary>For the app to tell problems apart, when a message alone isn't enough.</summary>
    public string? Code { get; init; }

    /// <summary>With code "alreadyUsed": when the reward was last used, if known.</summary>
    public string? UsedAt { get; init; }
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

public static class ApiErrors
{
    /// <summary>
    /// Answers errors the way the Node API's error handler does: { error, message } for an ApiError, invalidBody for a
    /// body that couldn't be read, and 500 internal (logged) for anything else.
    /// </summary>
    public static TBuilder WithApiErrors<TBuilder>(this TBuilder builder, ILogger log) where TBuilder : IEndpointConventionBuilder =>
        builder.AddEndpointFilter(async (invocation, next) =>
        {
            try { return await next(invocation); }
            catch (ApiError error) { return Json.Send(new { error = error.Code, message = error.Message }, error.Status); }
            catch (BodyError error) { return Json.Send(new { error = "invalidBody", message = error.Message }, error.Status); }
            catch (Exception error)
            {
                log.LogError(error, "Request failed.");
                return Json.Send(new { error = "internal", message = "Something went wrong. Try again." }, 500);
            }
        });
}
