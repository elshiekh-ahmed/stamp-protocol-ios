using 'app.bicep'

// Non-secret settings for the shared dev backend. Secrets live in Key Vault (see infra/README.md).
param envName = 'dev'
param imageTag = readEnvironmentVariable('IMAGE_TAG')
param registryName = readEnvironmentVariable('REGISTRY_NAME')
param keyVaultName = readEnvironmentVariable('KEY_VAULT_NAME')
param publicBaseURL = readEnvironmentVariable('PUBLIC_BASE_URL', '')
// Set both once api-dev.thejoeyy.site is bound (infra/README.md, "Permanent addresses").
param customDomainName = readEnvironmentVariable('CUSTOM_DOMAIN', '')
param customDomainCertificateName = readEnvironmentVariable('CUSTOM_DOMAIN_CERTIFICATE', '')

// The api container runs the ASP.NET backend (services/api-dotnet/). To go back to Node, see infra/README.md.
param apiImageName = 'joeyy-api-dotnet'

param passTypeId = 'pass.com.cafewallet.prototype'
param teamId = 'S23DT2V34P'
param prototypeMode = '1'
param nfcKeyMode = 'factory-test'

// The app's own database login (created once by a PostgreSQL Entra admin, member of joeyy-devs).
param databaseUser = 'joeyy-api-identity'

// Sign-in: shares Node's issuer and Key Vault signing key (auth-signing-key), with only Google enabled here.
param authIssuer = 'https://joeyy-api-node.happycoast-32e2d60b.westus.azurecontainerapps.io'
param signInMethods = 'google'
param googleClientIds = '461007702405-0fe1j629n2a79j3n0ss2mkoso67l9gqq.apps.googleusercontent.com'
