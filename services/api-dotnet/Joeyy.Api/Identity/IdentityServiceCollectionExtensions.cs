using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Identity;

public static class IdentityServiceCollectionExtensions
{
    /// <summary>Adds <see cref="IIdTokenVerifier"/>. Nothing is downloaded until the first sign-in.</summary>
    public static IServiceCollection AddIdTokenVerification(this IServiceCollection services)
    {
        // The first sign-in after Apple or Google changes a key waits for the new keys because of
        // Switch.Microsoft.IdentityModel.UpdateConfigAsBlocking, set in services/api-dotnet/Directory.Build.props.
        // It is not set here: the library caches it the first time any token handler is created, which can be earlier.

        services.AddSingleton<IConfigureOptions<IdTokenOptions>, ConfigureIdTokenOptions>();
        services.AddSingleton<IValidateOptions<IdTokenOptions>, ValidateIdTokenOptions>();
        services.AddOptions<IdTokenOptions>().ValidateOnStart();

        // The verifier keeps its client for the life of the app, so connections are recycled here (to follow DNS
        // changes) rather than by the factory.
        services.AddHttpClient(OidcIdTokenVerifier.HttpClientName, client =>
            {
                client.Timeout = TimeSpan.FromSeconds(5);
                client.MaxResponseContentBufferSize = 256 * 1024;
            })
            .ConfigurePrimaryHttpMessageHandler(() => new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                PooledConnectionLifetime = TimeSpan.FromMinutes(5),
            })
            .SetHandlerLifetime(Timeout.InfiniteTimeSpan);

        services.TryAddSingleton(TimeProvider.System);
        services.AddSingleton<IIdTokenVerifier, OidcIdTokenVerifier>();
        return services;
    }
}
