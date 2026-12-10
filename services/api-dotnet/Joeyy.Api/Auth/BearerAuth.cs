using System.Security.Claims;
using Joeyy.Api.Infrastructure;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Joeyy.Api.Auth;

public static class AuthSchemes
{
    public const string Partner = "PartnerBearer";
    public const string Customer = "CustomerBearer";
}

public static class AuthPolicies
{
    public const string Partner = "Partner";
    public const string Customer = "Customer";
}

public static class ClaimsPrincipalExtensions
{
    /// <summary>
    /// Returns the token's validated subject claim (1..255 characters), or null when absent or invalid.
    /// </summary>
    public static string? TryGetSubject(this ClaimsPrincipal user)
    {
        string? subject = null;
        foreach (var claim in user.FindAll(JwtRegisteredClaimNames.Sub))
        {
            if (subject is not null) return null;
            subject = claim.Value;
        }

        return !string.IsNullOrEmpty(subject) && subject.Length <= 255 ? subject : null;
    }

    public static string GetRequiredSubject(this ClaimsPrincipal user) =>
        user.TryGetSubject() ?? throw new InvalidOperationException("Authenticated user is missing a valid subject claim.");
}

internal sealed class JwtBearerOptionsConfigurator(TokenSigner signer, TimeProvider timeProvider)
    : IConfigureNamedOptions<JwtBearerOptions>
{
    private static readonly string[] AllowedAlgorithms = [SecurityAlgorithms.RsaSha256];

    public void Configure(JwtBearerOptions options) => Configure(Options.DefaultName, options);

    public void Configure(string? name, JwtBearerOptions options)
    {
        var audience = name switch
        {
            AuthSchemes.Partner => AuthConfig.PartnerAudience,
            AuthSchemes.Customer => AuthConfig.CustomerAudience,
            _ => null,
        };
        if (audience is null) return;

        options.MapInboundClaims = false;
        options.SaveToken = false;
        options.UseSecurityTokenValidators = false;
        options.TokenValidationParameters = new TokenValidationParameters
        {
            ValidateIssuerSigningKey = true,
            IssuerSigningKey = signer.VerificationKey,
            ValidateIssuer = true,
            ValidIssuer = signer.Issuer,
            ValidateAudience = true,
            ValidAudience = audience,
            ValidAlgorithms = AllowedAlgorithms,
            RequireSignedTokens = true,
            RequireExpirationTime = true,
            ValidateLifetime = true,
            ClockSkew = TimeSpan.FromSeconds(30),
            LifetimeValidator = ValidateLifetime,
        };

        options.Events = new JwtBearerEvents
        {
            OnTokenValidated = context =>
            {
                if (context.Principal?.TryGetSubject() is null)
                {
                    context.Fail("Invalid subject claim.");
                }

                return Task.CompletedTask;
            },
            OnChallenge = async context =>
            {
                context.HandleResponse();
                if (!context.Response.HasStarted)
                {
                    await WriteUnauthorizedAsync(context.HttpContext);
                }
            },
            OnForbidden = async context =>
            {
                if (!context.Response.HasStarted)
                {
                    await WriteUnauthorizedAsync(context.HttpContext);
                }
            },
        };
    }

    private bool ValidateLifetime(
        DateTime? notBefore,
        DateTime? expires,
        SecurityToken securityToken,
        TokenValidationParameters validationParameters)
    {
        if (expires is null) return false;

        var now = timeProvider.GetUtcNow().UtcDateTime;
        var skew = validationParameters.ClockSkew;
        var expiresUtc = expires.Value.ToUniversalTime();

        if (notBefore is { } nbf)
        {
            var nbfUtc = nbf.ToUniversalTime();
            if (expiresUtc < nbfUtc) return false;
            if (nbfUtc > now + skew) return false;
        }

        return expiresUtc > now - skew;
    }

    private static Task WriteUnauthorizedAsync(HttpContext httpContext)
    {
        httpContext.Response.StatusCode = StatusCodes.Status401Unauthorized;
        return httpContext.Response.WriteAsJsonAsync(
            new { error = "unauthorized", message = "Sign in again." },
            Json.Options,
            httpContext.RequestAborted);
    }
}

public static class BearerAuth
{
    public static IServiceCollection AddJoeyyAuth(this IServiceCollection services, string? devKeyPath = null)
    {
        services.TryAddSingleton(TimeProvider.System);

        services.AddOptions<AuthConfig>()
            .BindConfiguration(AuthConfig.SectionName)
            .Configure<IConfiguration>((options, config) =>
            {
                if (string.IsNullOrWhiteSpace(options.Mode)) options.Mode = config["AUTH_MODE"];
                if (string.IsNullOrWhiteSpace(options.Issuer)) options.Issuer = config["AUTH_ISSUER"];
                if (string.IsNullOrWhiteSpace(options.SigningKey)) options.SigningKey = config["AUTH_SIGNING_KEY"];
                if (string.IsNullOrWhiteSpace(options.NodeEnv)) options.NodeEnv = config["NODE_ENV"];
            })
            .ValidateOnStart();

        services.TryAddEnumerable(ServiceDescriptor.Singleton<IValidateOptions<AuthConfig>, AuthConfigValidator>());
        services.AddSingleton(sp => new TokenSigner(
            sp.GetRequiredService<IOptions<AuthConfig>>(),
            sp.GetRequiredService<TimeProvider>(),
            devKeyPath));
        services.TryAddEnumerable(ServiceDescriptor.Singleton<IConfigureOptions<JwtBearerOptions>, JwtBearerOptionsConfigurator>());

        // Leave DefaultScheme unset so existing /api/v1/* and /wallet/v1/* routes keep their own auth.
        services.AddAuthentication()
            .AddJwtBearer(AuthSchemes.Partner)
            .AddJwtBearer(AuthSchemes.Customer);

        services.AddAuthorizationBuilder()
            .AddPolicy(AuthPolicies.Partner, policy =>
                policy.AddAuthenticationSchemes(AuthSchemes.Partner).RequireAuthenticatedUser())
            .AddPolicy(AuthPolicies.Customer, policy =>
                policy.AddAuthenticationSchemes(AuthSchemes.Customer).RequireAuthenticatedUser());

        return services;
    }

    public static IEndpointRouteBuilder MapJoeyyAuth(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet("/.well-known/jwks.json", (HttpContext context, TokenSigner signer) =>
        {
            context.Response.Headers.CacheControl = "public, max-age=3600";
            return Json.Send(signer.Jwks);
        }).AllowAnonymous();

        return endpoints;
    }
}
