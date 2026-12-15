using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;

namespace Joeyy.Api.SignIn;

public static class SignInServiceCollectionExtensions
{
    /// <summary>
    /// Adds <see cref="SignInCodes"/> and the email sender: Azure Communication Services when it is set up, otherwise
    /// (dev only) the log. Register your own <see cref="ICodeSender"/> first to replace it, as the tests do.
    /// </summary>
    public static IServiceCollection AddSignInCodes(this IServiceCollection services)
    {
        services.AddSingleton<IConfigureOptions<SignInOptions>, ConfigureSignInOptions>();
        services.AddSingleton<IValidateOptions<SignInOptions>, ValidateSignInOptions>();
        services.AddOptions<SignInOptions>().ValidateOnStart();

        services.TryAddSingleton(TimeProvider.System);
        services.TryAddSingleton<ICodeSender>(provider =>
        {
            var options = provider.GetRequiredService<IOptions<SignInOptions>>().Value;
            return options.EmailSenderConfigured
                ? new AzureEmailSender(options.EmailEndpoint!, options.EmailFrom!)
                : ActivatorUtilities.CreateInstance<LogCodeSender>(provider);
        });
        services.AddSingleton<SignInCodes>();
        return services;
    }
}
