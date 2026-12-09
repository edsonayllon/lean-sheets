using System.Text.Json.Nodes;
using LeanSheets.Engine;
using Windows.ApplicationModel;
using Windows.Services.Store;
using WinRT.Interop;

namespace LeanSheets;

/// <summary>
/// Questions counted against the Microsoft Store's record of this install, and packs of them bought there as
/// developer-managed consumable add-ons. Microsoft's flow, as its docs describe it ("Manage product entitlements
/// from a service"):
///
/// 1. The server hands out a short-lived ticket (an Entra ID token for the audience
///    https://onestore.microsoft.com/b2b/keys/create/collections), at POST /microsoft/ticket.
/// 2. With it, StoreContext makes a Microsoft Store ID key for the person signed in to the Store
///    (GetCustomerCollectionsIdAsync). The key is a 30-day JWT; this side keeps it 14 days, as Microsoft's own
///    library does, and makes a new one when the server refuses it ("unverified" → refresh).
/// 3. Every request carries the key as <c>msStoreKey</c>. The server checks it by using it: it asks the Store's
///    collections API what the person owns and consumes a bought pack exactly once (a tracking id it keeps).
///
/// A pack's add-on in Partner Center has the same product id (its in-app offer token) as the server's pack.
/// Store calls need the window: StoreContext is initialised with its handle, on the UI thread.
/// </summary>
public sealed class MicrosoftStore : IQuestionStore
{
    /// <summary>Only the copy installed from the Microsoft Store has the store's record of its install.</summary>
    public static bool IsStoreInstall()
    {
        try
        {
            return Package.Current.SignatureKind == PackageSignatureKind.Store;
        }
        catch (InvalidOperationException)
        {
            return false; // not packaged
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            return false;
        }
    }

    private static readonly TimeSpan KeyLife = TimeSpan.FromDays(14);
    private readonly Dictionary<string, StoreProduct> _products = [];
    private StoreContext? _context;

    public bool CanAsk => true;
    public string WhyNot => "";

    private StoreContext Context(DocumentWindow? window)
    {
        if (_context is not null) return _context;
        _context = StoreContext.GetDefault();
        var host = window ?? Documents.Front;
        if (host is not null) InitializeWithWindow.Initialize(_context, WindowNative.GetWindowHandle(host));
        return _context;
    }

    private static HttpAssistantTransport Server() => new(string.IsNullOrEmpty(Settings.Current.AssistantApi)
        ? HttpAssistantTransport.Production : new Uri(Settings.Current.AssistantApi));

    public async Task<IReadOnlyDictionary<string, string>> CredentialsAsync(bool refresh, CancellationToken cancellation)
    {
        var settings = Settings.Current;
        if (!refresh && settings.StoreKey.Length > 0 && DateTime.UtcNow - settings.StoreKeyMade < KeyLife)
        {
            return new Dictionary<string, string> { ["msStoreKey"] = settings.StoreKey };
        }
        string ticket;
        try
        {
            using var server = Server();
            var (status, body) = await server.PostAsync("microsoft/ticket", "{}", cancellation);
            ticket = status == 200 ? JsonNode.Parse(body)?["ticket"]?.GetValue<string>() ?? "" : "";
        }
        catch (HttpRequestException)
        {
            throw new AssistantException("offline", true);
        }
        if (ticket.Length == 0) throw new AssistantException("unverified", false);
        if (settings.StoreInstall.Length == 0) settings.StoreInstall = Guid.NewGuid().ToString("N");
        // The second argument is only echoed back in the key; Microsoft doesn't check it. The server doesn't trust it.
        var key = await Context(null).GetCustomerCollectionsIdAsync(ticket, settings.StoreInstall);
        if (string.IsNullOrEmpty(key)) throw new AssistantException("unverified", false);
        settings.StoreKey = key;
        settings.StoreKeyMade = DateTime.UtcNow;
        settings.Save();
        return new Dictionary<string, string> { ["msStoreKey"] = key };
    }

    public async Task<IReadOnlyList<PackOffer>> OffersAsync(IReadOnlyList<QuestionPack> packs)
    {
        if (packs.Count == 0) return [];
        try
        {
            var found = await Context(null).GetAssociatedStoreProductsAsync(new[] { "UnmanagedConsumable" });
            if (found.ExtendedError is not null) return [];
            foreach (var product in found.Products.Values) _products[product.InAppOfferToken] = product;
        }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException)
        {
            return [];
        }
        return packs.Where(p => _products.ContainsKey(p.Product))
            .Select(p => (Pack: p, Product: _products[p.Product]))
            .OrderBy(x => x.Product.Price.FormattedBasePrice.Length).ThenBy(x => x.Pack.Questions)
            .Select(x => new PackOffer(x.Pack, x.Product.Price.FormattedPrice))
            .ToList();
    }

    public async Task<PurchaseOutcome> BuyAsync(QuestionPack pack, AssistantConversation conversation, DocumentWindow window)
    {
        if (!_products.TryGetValue(pack.Product, out var product)) return PurchaseOutcome.Cancelled;
        var result = await Context(window).RequestPurchaseAsync(product.StoreId);
        switch (result.Status)
        {
            case StorePurchaseStatus.Succeeded:
            case StorePurchaseStatus.AlreadyPurchased:
                // The server consumes it once, however often it's told, so this is safe to send again.
                await conversation.CreditAsync(new Dictionary<string, string> { ["msProduct"] = pack.Product });
                return PurchaseOutcome.Added;
            case StorePurchaseStatus.NotPurchased:
                return PurchaseOutcome.Cancelled;
            default:
                throw new AssistantException("offline", false);
        }
    }

    /// <summary>
    /// A pack that was paid for but not yet consumed (the app closed, the connection dropped) stays in the
    /// person's collection and can't be bought again until it is, so it's sent again each time the assistant opens.
    /// </summary>
    public async Task DeliverUnfinishedAsync(AssistantConversation conversation)
    {
        StoreProductQueryResult owned;
        try
        {
            owned = await Context(null).GetUserCollectionAsync(new[] { "UnmanagedConsumable" });
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            return;
        }
        if (owned.ExtendedError is not null) return;
        foreach (var product in owned.Products.Values)
        {
            try
            {
                await conversation.CreditAsync(new Dictionary<string, string> { ["msProduct"] = product.InAppOfferToken });
            }
            catch (AssistantException)
            {
                // Sent again next time.
            }
        }
    }
}
