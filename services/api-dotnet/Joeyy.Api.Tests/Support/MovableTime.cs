namespace Joeyy.Api.Tests.Support;

/// <summary>A clock that starts at the real time (the fake providers sign with it) and can be moved forward.</summary>
public sealed class MovableTime : TimeProvider
{
    private TimeSpan offset;
    public override DateTimeOffset GetUtcNow() => DateTimeOffset.UtcNow + offset;
    public void Advance(TimeSpan by) => offset += by;
}
