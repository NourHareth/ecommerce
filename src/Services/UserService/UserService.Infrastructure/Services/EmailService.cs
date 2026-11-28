using AmCart.UserService.Application.Interfaces;
using Microsoft.Extensions.Logging;

namespace AmCart.UserService.Infrastructure.Services;

/// <summary>
/// Placeholder e-mail sender: no message leaves the system, the call is only logged.
/// C7 (OWASP A09:2025, CWE-532): it used to log the full verification and password-reset LINKS,
/// tokens included, together with the recipient's address. Anyone able to read the logs could
/// then reset any user's password. It now logs only the kind of message: no link, no token and
/// no address, not even masked (CodeQL flagged a masked address as personal data reaching a log).
/// The request's correlation ID, in the log scope, still ties the line to the user action.
/// </summary>
public class EmailService : IEmailService
{
    private readonly ILogger<EmailService> _logger;

    public EmailService(ILogger<EmailService> logger)
    {
        _logger = logger;
    }

    public Task SendEmailVerificationAsync(string email, string firstName, string verificationLink, CancellationToken ct = default)
    {
        _logger.LogInformation("{Event}: e-mail verification message prepared", "email.verification");
        return Task.CompletedTask;
    }

    public Task SendPasswordResetAsync(string email, string firstName, string resetLink, CancellationToken ct = default)
    {
        _logger.LogInformation("{Event}: password reset message prepared", "email.password_reset");
        return Task.CompletedTask;
    }

    public Task SendWelcomeEmailAsync(string email, string firstName, CancellationToken ct = default)
    {
        _logger.LogInformation("{Event}: welcome message prepared", "email.welcome");
        return Task.CompletedTask;
    }
}
