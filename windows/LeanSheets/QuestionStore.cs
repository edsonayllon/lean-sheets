using LeanSheets.Engine;

namespace LeanSheets;

public enum PurchaseOutcome { Added, Cancelled, Pending }

/// <summary>A pack as it's offered: what the server says it's worth, at the store's price.</summary>
public sealed record PackOffer(QuestionPack Pack, string Price);

/// <summary>
/// Where this copy's questions are counted and bought. The copy from the Microsoft Store has the store's record of
/// its install and sells packs; a copy built here or downloaded from GitHub has neither, and says so.
/// </summary>
public interface IQuestionStore
{
    bool CanAsk { get; }
    /// <summary>Said in the panel when <see cref="CanAsk"/> is false.</summary>
    string WhyNot { get; }
    Task<IReadOnlyDictionary<string, string>> CredentialsAsync(bool refresh, CancellationToken cancellation);
    Task<IReadOnlyList<PackOffer>> OffersAsync(IReadOnlyList<QuestionPack> packs);
    Task<PurchaseOutcome> BuyAsync(QuestionPack pack, AssistantConversation conversation, DocumentWindow window);
    /// <summary>Purchases paid for but not yet credited (the app was closed, the connection dropped) are sent again.</summary>
    Task DeliverUnfinishedAsync(AssistantConversation conversation);
}

public static class QuestionStores
{
    private static IQuestionStore? _current;

    public static IQuestionStore Current => _current ??= Choose();

    /// <summary>For the Store's screenshots: no packs, prices or buying anywhere (LEANSHEETS_SCREENSHOTS=1).</summary>
    public static bool ForScreenshots => Environment.GetEnvironmentVariable("LEANSHEETS_SCREENSHOTS") == "1";

    private static IQuestionStore Choose()
    {
        // The functions emulator runs on this PC and has no store to ask, so a made-up install stands in.
        var api = Settings.Current.AssistantApi;
        if (Uri.TryCreate(api, UriKind.Absolute, out var uri) && uri.Host is "127.0.0.1" or "localhost") return new LocalStore();
        return MicrosoftStore.IsStoreInstall() ? new MicrosoftStore() : new NotInThisCopy();
    }

    private sealed class NotInThisCopy : IQuestionStore
    {
        public bool CanAsk => false;
        public string WhyNot => "The assistant comes with the copy of Lean Sheets from the Microsoft Store. This copy lets an AI you already use, such as Claude Code, work on your files through its MCP server, lean-sheets-mcp.";
        public Task<IReadOnlyDictionary<string, string>> CredentialsAsync(bool refresh, CancellationToken cancellation) => throw new AssistantException("unverified", false);
        public Task<IReadOnlyList<PackOffer>> OffersAsync(IReadOnlyList<QuestionPack> packs) => Task.FromResult<IReadOnlyList<PackOffer>>([]);
        public Task<PurchaseOutcome> BuyAsync(QuestionPack pack, AssistantConversation conversation, DocumentWindow window) => Task.FromResult(PurchaseOutcome.Cancelled);
        public Task DeliverUnfinishedAsync(AssistantConversation conversation) => Task.CompletedTask;
    }

    /// <summary>The emulator's stand-in install, as the Mac app's "dev:local".</summary>
    private sealed class LocalStore : IQuestionStore
    {
        public bool CanAsk => true;
        public string WhyNot => "";
        public Task<IReadOnlyDictionary<string, string>> CredentialsAsync(bool refresh, CancellationToken cancellation) =>
            Task.FromResult<IReadOnlyDictionary<string, string>>(new Dictionary<string, string> { ["appTransaction"] = "dev:local" });
        public Task<IReadOnlyList<PackOffer>> OffersAsync(IReadOnlyList<QuestionPack> packs) => Task.FromResult<IReadOnlyList<PackOffer>>([]);
        public Task<PurchaseOutcome> BuyAsync(QuestionPack pack, AssistantConversation conversation, DocumentWindow window) => Task.FromResult(PurchaseOutcome.Cancelled);
        public Task DeliverUnfinishedAsync(AssistantConversation conversation) => Task.CompletedTask;
    }
}
