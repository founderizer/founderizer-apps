using System;
using System.Globalization;

namespace Founderizer.Core.Members;

/// <summary>**A message's time as the screens take it**: the hub's whole seconds since 1970 go up to 2^53 − 1
/// (<see cref="SharedLinkMessage.Whole"/>), far past the last date that .NET holds. A second out of that range, with a
/// day's room for each zone, has no local time: the screens write none, and no date's throw ends the app at each start.</summary>
public static class SharedLinkTimes
{
    /// <summary>The first and the last second whose local time each zone holds: 0001-01-02 and 9999-12-30, UTC.</summary>
    public const long First = -62_135_596_800L + 86_400, Last = 253_402_300_799L - 86_400;

    /// <summary>The time of <paramref name="at"/> in <paramref name="zone"/>, or null for a second out of range.</summary>
    public static DateTimeOffset? Local(long at, TimeZoneInfo zone) =>
        at is >= First and <= Last ? TimeZoneInfo.ConvertTime(DateTimeOffset.FromUnixTimeSeconds(at), zone) : null;
}

/// <summary>**The app's own words of a member's companies**, in English and in Spanish (the Mac's <c>SharedLinkWords</c>
/// and catalog; the owner's cards <c>b9-check</c>, 28 November 2026, and <c>b9-join-ends-camera</c>, 29 November 2026,
/// with "this PC" / "este PC" where the phone says "this phone"; the Spanish of words-pass-2026-11-28.md). The other fleet
/// gives names and codes, never a sentence: each line here is the app's, with a name of the other side as its one value.
/// **No line beside a number names the other side** (a-join-wire.md section 10): the wait and the check have fixed words.</summary>
public sealed class SharedLinkWords
{
    private readonly bool spanish;

    private SharedLinkWords(bool spanish) => this.spanish = spanish;

    public static readonly SharedLinkWords English = new(false), Spanish = new(true);

    /// <summary>The words of a language: <c>es</c> or <c>en</c>.</summary>
    public static SharedLinkWords For(string language) => language == "es" ? Spanish : English;

    /// <summary>**The language of the app's own screens**, which Connect sends so that the hub writes its chat sentences in
    /// it (B9 10.21, point 3): <c>es</c> while the screens are in Spanish, else <c>en</c>.</summary>
    public static string Language(CultureInfo culture) => culture.TwoLetterISOLanguageName == "es" ? "es" : "en";

    private string Say(string english, string spanishWords) => spanish ? spanishWords : english;

    // ---------------------------------------------------------------- the code page (a-join-wire.md 10)

    /// <summary>The check letter fails: no call goes out.</summary>
    public string TypingFault => Say("This code has a typing fault. Check it.", "Este código tiene un error de escritura. Revísalo.");

    /// <summary>A code that does not work now: <c>404</c>, a <c>full</c> with <c>ended</c>, six <c>hello</c>s with no
    /// offer, the third number, an end by time, a long hold.</summary>
    public string NotNow => Say("This code does not work now. Check it, or ask for a new one.", "Este código no funciona ahora. Revísalo o pide uno nuevo.");

    /// <summary>The owner refused this PC; <paramref name="from"/> is the offer's <c>from</c>, read before the press.</summary>
    public string Refused(string from) => Say($"{from} did not let this PC in.", $"{from} no ha dejado entrar a este PC.");

    /// <summary>Three wrong numbers: the line names no person, as the wait that comes next.</summary>
    public string Again => Say("Ask again. Tell the person who invited you the new number.",
                               "Vuelve a pedir unirte. Dile el número nuevo a la persona que te invitó.");

    /// <summary>The orange line of the code page for an end of a code.</summary>
    public string Line(SharedLinkCodeLine line) => line.Kind switch
    {
        SharedLinkCodeLineKind.Refused => Refused(line.From ?? ""),
        SharedLinkCodeLineKind.Again => Again,
        _ => NotNow,
    };

    // ---------------------------------------------------------------- the wait and the check (5b)

    /// <summary>The title of the wait, over the number.</summary>
    public string WaitTitle => Say("Waiting to be let in", "Esperando a que te dejen entrar");

    /// <summary>The line under the number: "only this number", so that no name of the other end stands beside it.</summary>
    public string WaitLine => Say("Tell the person who invited you only this number.", "Dile solo este número a la persona que te invitó.");

    /// <summary>The title of the check page.</summary>
    public string CheckTitle => Say("One more step", "Un paso más");

    /// <summary>The line of the check page; a device code's check takes its digits from the person's other device.</summary>
    public string CheckLine(SharedLinkPurpose? kind) => kind == SharedLinkPurpose.Device
        ? Say("Type the 4 digits that your other device shows.", "Escribe los 4 dígitos que muestra tu otro dispositivo.")
        : Say("Type the 4 digits that the person who invited you says.", "Escribe los 4 dígitos que te diga la persona que te invitó.");

    /// <summary>A wrong value of the check.</summary>
    public string CheckWrong(SharedLinkPurpose? kind) => kind == SharedLinkPurpose.Device
        ? Say("These digits do not match. Check them on your other device.", "Estos dígitos no coinciden. Compruébalos en tu otro dispositivo.")
        : Say("These digits do not match. Check them with the person who invited you.", "Estos dígitos no coinciden. Compruébalos con la persona que te invitó.");

    /// <summary>The third wrong value: the page has only this line and Back.</summary>
    public string CheckEnd(SharedLinkPurpose? kind) => kind == SharedLinkPurpose.Device
        ? Say("The digits did not match 3 times, so this PC did not join. Start Add device again on your other device.",
              "Los dígitos no han coincidido 3 veces, así que este PC no se ha unido. Vuelve a pulsar «Añadir dispositivo» en tu otro dispositivo.")
        : Say("The digits did not match 3 times, so this PC did not join. Tell the person who invited you.",
              "Los dígitos no han coincidido 3 veces, así que este PC no se ha unido. Díselo a la persona que te invitó.");

    // ---------------------------------------------------------------- a company and its chats (B9 E10)

    /// <summary>The heading of a company with no name of its own (spec 7.2).</summary>
    public string SharedBy(string from) => Say($"Shared by {from}", $"Compartido por {from}");

    /// <summary>The muted words after a company's name that does not answer (D7).</summary>
    public string DoesNotAnswer => Say("Does not answer", "No responde");

    /// <summary>The band over a company's chat that does not answer.</summary>
    public string CompanyDoesNotAnswer(string company) => Say($"{company} does not answer.", $"{company} no responde.");

    /// <summary>The composer's words of a link that the company ended.</summary>
    public string NoLongerShared => Say("No longer shared", "Ya no se comparte");

    /// <summary>**Leave of the company that became this PC's own <c>leave</c>** (no answer within 120 seconds, or a
    /// refusal): the true words, as B9's.</summary>
    public string LeftAlone(string company, string from) =>
        Say($"{company} goes from this PC now. Your other devices and chat apps stay in {company}: use Leave on another device, or ask {from}.",
            $"{company} se borra de este PC ahora. Tus otros dispositivos y apps de chat siguen en {company}: usa «Salir» en otro dispositivo o pídeselo a {from}.");

    /// <summary>The line under a member's message that did not go, by the code of the hub's answer (spec 7.2); null for
    /// <c>newer</c> and <c>slow</c>, which have none.</summary>
    public string? NotSent(string code, SharedAgentName agent) => code switch
    {
        "newer" or "slow" => null,
        "cannot_chat" => Say($"Not sent. {agent.Sentence} cannot chat now.", $"No enviado. {agent.Sentence} no puede responder en el chat ahora."),
        "too_long" => Say("Not sent. The limit is 4,000 characters.", "No enviado. El límite es de 4.000 caracteres."),
        "limit" => Say("Not sent. You reached today's limit.", "No enviado. Has llegado al límite de hoy."),
        "secret" => Say("Not sent. The message held a saved secret.", "No enviado. El mensaje contenía un secreto guardado."),
        _ => Say("Not sent.", "No enviado."),
    };

    /// <summary>The word of a task's state, for its mark's tooltip and a screen reader.</summary>
    public string JobState(SharedJobState state) => state switch
    {
        SharedJobState.Working => Say("Working", "Trabajando"),
        SharedJobState.Done => Say("Done", "Hecho"),
        SharedJobState.Failed => Say("Failed", "Error"),
        _ => Say("Canceled", "Cancelada"),
    };

    /// <summary>A task's title as the list shows it: the app's own word for a task where the hub sends an empty title.</summary>
    public string JobTitle(SharedJob job) => job.Title.Length > 0 ? job.Title : Say("Task", "Tarea");
}
