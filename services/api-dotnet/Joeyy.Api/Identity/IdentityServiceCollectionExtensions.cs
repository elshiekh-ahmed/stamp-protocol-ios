using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.Identity;

public static class IdentityServiceCollectionExtensions
{
    /// <summary>Adds <see cref="IIdTokenVerifier"/>. Nothing is downloaded until the first sign-in.</summary>
    public static IServiceCollection AddIdTokenVerification(this IServiceCollection services)
    {
        // By default the library fetches changed keys in the background, so the first sign-in after Apple or Google
        // changes a key would fail. This documented switch makes that sign-in wait for the new keys instead. It is
        // process-wide and read once, so it is set here, before anything uses the library.
        AppContext.SetSwitch("Switch.Microsoft.IdentityModel.UpdateConfigAsBlocking", true);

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
