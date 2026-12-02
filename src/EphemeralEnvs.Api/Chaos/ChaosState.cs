namespace EphemeralEnvs.Api.Chaos;

/// <summary>
/// The current chaos settings of this instance, in memory: with several API replicas a PUT reaches one of them, and a
/// restart switches chaos off. Reads and swaps are atomic (the record is immutable).
/// </summary>
public sealed class ChaosState
{
    private volatile ChaosSettings _current = new();

    public ChaosSettings Current => _current;

    public void Set(ChaosSettings settings) => _current = settings;

    public void Reset() => _current = new ChaosSettings();
}
