# MailPulse – en sikker e-postapp for Mac

> MailPulse het tidligere SMail, og før det SikkerPost. Koden og Xcode-prosjektet heter fortsatt `SikkerPost`, men appen du installerer heter **MailPulse**. Last ned siste versjon som `MailPulse.zip` fra [nedlastingssiden](https://github.com/seriksso-maker/sikkerpost/releases/tag/siste).

Første versjon (MVP): legg til konto, se innboksen, les e-post, svar og skriv ny e-post.
Fungerer med **Gmail**, iCloud, Fastmail, Outlook og andre som støtter IMAP/SMTP.

## Sikkerhet – hva appen gjør

| Tiltak | Hva det betyr for deg |
|---|---|
| Kun kryptert tilkobling (TLS 1.2+) | IMAP bare på port 993, SMTP bare på 465 eller 587 med påkrevd STARTTLS. Appen nekter å sende passord ukryptert. |
| Sertifikatsjekk | macOS sjekker serverens sertifikat. Falske/ugyldige sertifikater avvises, uten «godta likevel». |
| Passord i nøkkelringen | Lagres kryptert i macOS-nøkkelringen, bare på denne Macen og bare når den er låst opp. Aldri i vanlige filer. |
| Ingen sporing | Eksterne bilder, sporingspiksler, skrifter og CSS fra nettet blokkeres. Avsender ser ikke når/om du åpner e-posten. |
| JavaScript av | Skript i e-post kjøres aldri. Skjemaer kan ikke sendes. |
| Phishing-vern | Når du klikker en lenke, vises den *ekte* adressen før noe åpnes. |
| Ingenting på disk | E-post holdes kun i minnet mens appen er åpen. Ingen cache, ingen cookies. |
| Sandkasse | Appen kan kun koble seg ut på nettet. Den kan ikke lese filene dine eller andre apper. |
| Vern mot injeksjon | Adresser og emne renses, slik at ingen kan smugle inn ekstra e-posthoder eller serverkommandoer. |
| Personvern | Macens navn/IP sendes ikke i SMTP-hilsenen. |

## Gmail – slik gjør du det

Google tillater ikke vanlig passord i e-postapper. Bruk et **app-passord**:

1. Slå på totrinnsbekreftelse: <https://myaccount.google.com/security>
2. Lag et app-passord: <https://myaccount.google.com/apppasswords> (gi det navnet «MailPulse»).
3. Google viser 16 bokstaver, f.eks. `abcd efgh ijkl mnop`. Lim dem inn i feltet «App-passord» i appen (mellomrom fjernes automatisk).
4. Velg «Gmail» som leverandør, skriv e-postadressen din og trykk **Koble til**.

App-passordet kan når som helst trekkes tilbake på samme side hos Google.
(Innlogging med «Logg på med Google»/OAuth krever at appen registreres hos Google og er planlagt i en senere versjon.)

## Bygge og kjøre i Xcode (ca. 10 minutter)

Du trenger **Xcode** (gratis i App Store) og macOS 12 (Monterey) eller nyere.

1. Åpne Xcode → **File → New → Project…** → velg **macOS → App** → Next.
2. Product Name: `SikkerPost`. Interface: **SwiftUI**. Language: **Swift**. Lagre hvor du vil.
3. I venstre panel: slett filene `ContentView.swift` og `SikkerPostApp.swift` som Xcode lagde (velg «Move to Trash»).
4. Dra alle `.swift`-filene fra mappen `SikkerPost/` i denne pakken inn i den gule `SikkerPost`-mappen i Xcode. Kryss av for «Copy items if needed».
5. Klikk på det blå prosjektikonet øverst → velg target **SikkerPost** → fanen **Signing & Capabilities**:
   - Under **App Sandbox**: kryss av for **Outgoing Connections (Client)**. Ikke kryss av for noe annet.
   - Under **Signing**: velg ditt Apple-ID-team (eller «Sign to Run Locally»).
6. Trykk **▶︎ (Cmd+R)**. Appen starter.

**Alternativ for viderekomne:** med [XcodeGen](https://github.com/yonaskolb/XcodeGen) kan du kjøre `brew install xcodegen && xcodegen` i denne mappen. Da lages prosjektet automatisk fra `project.yml`, med sandkasse og hardened runtime ferdig satt opp.

## Bruk

- **Cmd+R**: hent ny post · **Cmd+N**: ny e-post · **Cmd+Return**: send
- «Vis som ren tekst» viser e-posten uten HTML i det hele tatt (tryggest).
- «Logg ut og slett passord» fjerner passordet fra nøkkelringen.

## Begrensninger i denne versjonen

- Kun én konto og bare innboksen (de 50 nyeste).
- Vedlegg kan sendes, og vedlegg i mottatt e-post kan lagres (klikk på vedlegget, eller «Lagre alle»). Vedlegg åpnes aldri automatisk, og lagrede filer får karantenemerke så macOS sjekker dem før de åpnes.
- Sendt e-post lagres i «Sendt» automatisk hos Gmail, men ikke hos alle andre leverandører.
- Ingen OAuth («Logg på med Google/Microsoft») ennå. Microsoft-kontoer kan derfor kreve ekstra oppsett.

## Filoversikt

| Fil | Innhold |
|---|---|
| `SecureConnection.swift` | Kryptert nettverkstilkobling (TLS) |
| `IMAPClient.swift` | Henter e-post fra serveren |
| `SMTPClient.swift` | Sender e-post |
| `MIME.swift` | Tolker e-postformatet (tegnsett, vedlegg, HTML/tekst) |
| `Keychain.swift` | Lagrer passordet i nøkkelringen |
| `SafeHTMLView.swift` | Trygg visning av HTML-e-post |
| `MailStore.swift` | Appens tilstand |
| `*View.swift`, `SikkerPostApp.swift` | Skjermbildene |
