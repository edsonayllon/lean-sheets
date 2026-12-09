using System.Text.Json.Serialization;

namespace LeanSheets;

/// <summary>
/// The app's own JSON (settings, crash-recovery notes), written by generated code instead of reflection, so it
/// still works in the trimmed build.
/// </summary>
[JsonSourceGenerationOptions(WriteIndented = true)]
[JsonSerializable(typeof(Settings))]
[JsonSerializable(typeof(Recovery.Note))]
internal sealed partial class AppJson : JsonSerializerContext;
