using System.Net;
using System.Text;
using System.Text.Json.Nodes;

namespace LeanSheets.Engine;

public sealed record QuestionsLeft(int Free, int Paid)
{
    public int Total => Free + Paid;
}

/// <summary>A pack of questions the store sells, as the server names it.</summary>
public sealed record QuestionPack(string Product, int Questions);

/// <summary>One call the model asks the app to run on the spreadsheet. <see cref="Chip"/> is it in a few words.</summary>
public sealed record ToolCall(string Id, string Name, JsonNode? Input, string Chip);

/// <summary>
/// The assistant stopped. <see cref="Code"/> is the server's code (no_questions, busy, unverified, ...), or
/// "offline" when it couldn't be reached. <see cref="Resumable"/>: the same question can be carried on later.
/// </summary>
public sealed class AssistantException(string code, bool resumable) : Exception(code)
{
    public string Code { get; } = code;
    public bool Resumable { get; } = resumable;
}

/// <summary>How a request reaches the server. Throws <see cref="HttpRequestException"/> when it can't.</summary>
public interface IAssistantTransport
{
    Task<(int Status, string Body)> PostAsync(string path, string body, CancellationToken cancellation);
}

/// <summary>
/// The install's record, as the request's fields (the Microsoft Store ID key). <c>refresh</c> asks for a newly
/// made one: the server wouldn't accept the last. Throws <see cref="AssistantException"/> ("unverified") when the
/// store can't give one.
/// </summary>
public delegate Task<IReadOnlyDictionary<string, string>> CredentialProvider(bool refresh, CancellationToken cancellation);

/// <summary>
/// Requests to Lean Sheets' server over HTTPS. Nothing is cached or kept, and no cookies: answers hold a
/// person's cells.
/// </summary>
public sealed class HttpAssistantTransport(Uri baseAddress) : IAssistantTransport, IDisposable
{
    public static readonly Uri Production = new("https://sheets.ayllonlabs.com/api/v1/");

    private readonly HttpClient _client = new(new SocketsHttpHandler { UseCookies = false, AutomaticDecompression = DecompressionMethods.All })
    {
        BaseAddress = baseAddress.AbsoluteUri.EndsWith('/') ? baseAddress : new Uri(baseAddress.AbsoluteUri + "/"),
        // The server gives up on a step at 60 seconds.
        Timeout = TimeSpan.FromSeconds(65),
    };

    public async Task<(int Status, string Body)> PostAsync(string path, string body, CancellationToken cancellation)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, path) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        request.Headers.CacheControl = new() { NoStore = true, NoCache = true };
        using var response = await _client.SendAsync(request, cancellation);
        return ((int)response.StatusCode, await response.Content.ReadAsStringAsync(cancellation));
    }

    public void Dispose() => _client.Dispose();
}

/// <summary>
/// One conversation with the assistant about one open spreadsheet: the engine's AssistantLoop (the same one the
/// Mac app runs), carried out here with a transport, the store's record of the install, and a tool runner that
/// changes the document. Use it from the UI thread: tools run where the document lives.
/// </summary>
public sealed class AssistantConversation : IDisposable
{
    private long _handle = Native.ls_assistant_new();
    private readonly IAssistantTransport _transport;
    private readonly CredentialProvider _credentials;

    public AssistantConversation(IAssistantTransport transport, CredentialProvider credentials)
    {
        _transport = transport;
        _credentials = credentials;
    }

    public QuestionsLeft? Left { get; private set; }
    public IReadOnlyList<QuestionPack> Packs { get; private set; } = [];
    public bool CanResume { get; private set; }

    public void Dispose()
    {
        if (_handle != 0) Native.ls_assistant_close(_handle);
        _handle = 0;
    }

    /// <summary>What the panel says when a question stops, with what it had done.</summary>
    public string FailureMessage(AssistantException failure, bool wrote, bool notCounted) =>
        Step(new JsonObject { ["method"] = "failureMessage", ["code"] = failure.Code, ["wrote"] = wrote, ["notCounted"] = notCounted })["message"]?.GetValue<string>() ?? failure.Code;

    public void Reset() => Step(new JsonObject { ["method"] = "reset" });
    public void Abandon() => Step(new JsonObject { ["method"] = "abandon" });

    /// <summary>Asks a question and returns the answer's text. <paramref name="runTool"/> runs each tool call, in order.</summary>
    public async Task<string> AskAsync(string question, Func<ToolCall, (string Text, bool IsError)> runTool, CancellationToken cancellation = default)
    {
        var done = await Drive(new JsonObject { ["method"] = "ask", ["question"] = question }, runTool, cancellation);
        return done["text"]?.GetValue<string>() ?? "";
    }

    /// <summary>Carries on the question that stopped partway.</summary>
    public async Task<string> ResumeAsync(Func<ToolCall, (string Text, bool IsError)> runTool, CancellationToken cancellation = default)
    {
        var done = await Drive(new JsonObject { ["method"] = "resume" }, runTool, cancellation);
        return done["text"]?.GetValue<string>() ?? "";
    }

    /// <summary>Asks the server how many questions are left and what it sells. Costs nothing.</summary>
    public async Task<QuestionsLeft> RefreshLeftAsync(CancellationToken cancellation = default)
    {
        await Drive(new JsonObject { ["method"] = "refreshLeft" }, null, cancellation);
        return Left ?? throw new AssistantException("invalid_response", false);
    }

    /// <summary>Hands the server a purchase's record. Safe to send again: it's credited once.</summary>
    public async Task<QuestionsLeft> CreditAsync(IReadOnlyDictionary<string, string> purchase, CancellationToken cancellation = default)
    {
        var fields = new JsonObject();
        foreach (var (key, value) in purchase) fields[key] = value;
        await Drive(new JsonObject { ["method"] = "credit", ["fields"] = fields }, null, cancellation);
        return Left ?? throw new AssistantException("invalid_response", false);
    }

    private JsonObject Step(JsonObject request)
    {
        if (_handle == 0) throw new ObjectDisposedException(nameof(AssistantConversation));
        var answer = JsonNode.Parse(Native.Take(Native.ls_assistant(_handle, request.ToJsonString()))) as JsonObject
            ?? throw new AssistantException("invalid_response", false);
        if (answer["error"] is not null) throw new AssistantException("invalid_response", false);
        CanResume = answer["canResume"]?.GetValue<bool>() ?? false;
        if (answer["left"] is JsonObject left)
        {
            Left = new QuestionsLeft((int)(left["free"]?.GetValue<double>() ?? 0), (int)(left["paid"]?.GetValue<double>() ?? 0));
        }
        if (answer["packs"] is JsonArray packs)
        {
            Packs = packs.Select(p => new QuestionPack(p?["product"]?.GetValue<string>() ?? "", (int)(p?["questions"]?.GetValue<double>() ?? 0)))
                .Where(p => p.Product.Length > 0 && p.Questions > 0).ToList();
        }
        return answer;
    }

    private void Stop() => Step(new JsonObject { ["method"] = "stop" });

    private async Task<JsonObject> Drive(JsonObject first, Func<ToolCall, (string Text, bool IsError)>? runTool, CancellationToken cancellation)
    {
        var next = Step(first);
        while (true)
        {
            switch (next["next"]?.GetValue<string>())
            {
                case "credentials":
                {
                    IReadOnlyDictionary<string, string> record;
                    try
                    {
                        record = await _credentials(next["refresh"]?.GetValue<bool>() ?? false, cancellation);
                    }
                    catch (AssistantException failure)
                    {
                        next = Step(new JsonObject { ["method"] = "failed", ["code"] = failure.Code });
                        break;
                    }
                    catch
                    {
                        Stop();
                        throw;
                    }
                    var fields = new JsonObject();
                    foreach (var (key, value) in record) fields[key] = value;
                    next = Step(new JsonObject { ["method"] = "credentials", ["fields"] = fields });
                    break;
                }
                case "post":
                {
                    (int Status, string Body) answer;
                    try
                    {
                        cancellation.ThrowIfCancellationRequested();
                        answer = await _transport.PostAsync(next["path"]!.GetValue<string>(), next["body"]!.GetValue<string>(), cancellation);
                    }
                    catch (HttpRequestException)
                    {
                        next = Step(new JsonObject { ["method"] = "failed", ["code"] = "offline" });
                        break;
                    }
                    catch (TaskCanceledException) when (!cancellation.IsCancellationRequested)
                    {
                        // HttpClient's own timeout: the same as a lost connection.
                        next = Step(new JsonObject { ["method"] = "failed", ["code"] = "offline" });
                        break;
                    }
                    catch
                    {
                        Stop();
                        throw;
                    }
                    next = Step(new JsonObject { ["method"] = "receive", ["status"] = answer.Status, ["body"] = answer.Body });
                    break;
                }
                case "runTools":
                {
                    if (runTool is null) { Stop(); throw new AssistantException("invalid_response", false); }
                    var results = new JsonArray();
                    foreach (var node in next["calls"] as JsonArray ?? [])
                    {
                        if (cancellation.IsCancellationRequested) { Stop(); cancellation.ThrowIfCancellationRequested(); }
                        var call = new ToolCall(node?["id"]?.GetValue<string>() ?? "", node?["name"]?.GetValue<string>() ?? "",
                            node?["input"]?.DeepClone(), node?["chip"]?.GetValue<string>() ?? "");
                        var (text, isError) = runTool(call);
                        results.Add((JsonNode)new JsonObject { ["text"] = text, ["isError"] = isError });
                    }
                    next = Step(new JsonObject { ["method"] = "toolResults", ["results"] = results });
                    break;
                }
                case "answered":
                case "left":
                    return next;
                case "failed":
                    throw new AssistantException(next["code"]?.GetValue<string>() ?? "invalid_response", next["resumable"]?.GetValue<bool>() ?? false);
                default:
                    throw new AssistantException("invalid_response", false);
            }
        }
    }
}
