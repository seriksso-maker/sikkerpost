# SentIQ – en sikker e-postapp for Mac

Last ned siste versjon som `SentIQ-Mac.zip` fra [nedlastingssiden](https://github.com/seriksso-maker/sikkerpost/releases/tag/siste), pakk ut og dra SentIQ.app til Programmer. Appen oppdaterer seg selv etterpå («Se etter oppdateringer» i SentIQ-menyen).

Fungerer med **Gmail** (Logg inn med Google eller app-passord), iCloud, Outlook, Fastmail, Domeneshop og andre som støtter IMAP/SMTP. Flere kontoer, «Alle innbokser», samtaler, vedlegg, HTML-e-post, regler, kategorier, lokalt spamfilter, S/MIME, planlagt sending og AI-hjelp (Apple Intelligence eller Claude).

> Kode, mappe og Xcode-prosjekt heter fortsatt `SikkerPost` (appens første navn). Bundle-ID `no.steinar.sikkerpost` og nøkkelringtjenesten må beholdes, ellers mister appen kontoene og passordene.

## Sikkerhet

| Tiltak | Hva det betyr |
|---|---|
| Kun kryptert tilkobling (TLS 1.2+) | IMAP bare på port 993, SMTP bare på 465 eller 587 med påkrevd STARTTLS. |
| Sertifikatsjekk | macOS sjekker serverens sertifikat. Ugyldige sertifikater avvises, uten «godta likevel». |
| Passord i nøkkelringen | Bare i macOS-nøkkelringen, bare på denne Macen. Aldri i vanlige filer. |
| Ingen sporing | Bilder, sporingspiksler, skrifter og CSS fra nettet blokkeres til du selv velger å laste dem ned. |
| JavaScript av | Skript i e-post kjøres aldri, og skjemaer kan ikke sendes. |
| Phishing-vern | Den ekte adressen vises før en lenke åpnes. Mistenkelige avsendere merkes. |
| E-post bare i minnet | E-post lagres ikke på disken. Bare kontakter og spamfilteret (ord som SHA-256) lagres lokalt. |
| Sandkasse | Appen får bare nett, filer du selv velger, og (valgfritt) Kontakter. |

## Bygge

Appen bygges automatisk av GitHub Actions ved hver push (`.github/workflows/build.yml`), som universal app (Apple Silicon og Intel, macOS 12+). Hver push publiserer til nedlastingen «siste».

Lokalt: `brew install xcodegen && xcodegen`, åpne `SikkerPost.xcodeproj` og kjør.

## Filer (utvalg)

| Fil | Innhold |
|---|---|
| `SecureConnection.swift`, `IMAPClient.swift`, `SMTPClient.swift` | Kryptert tilkobling, henting og sending |
| `MIME.swift` | Tolker e-postformatet (tegnsett, vedlegg, HTML/tekst) |
| `MailStore.swift`, `Performance.swift` | Appens tilstand, forbindelsesbasseng og buffere |
| `Keychain.swift`, `GoogleOAuth.swift` | Passord i nøkkelringen, Logg inn med Google |
| `SafeHTMLView.swift`, `Safety.swift` | Trygg visning av HTML og vurdering av avsendere |
| `UpdateChecker.swift`, `SikkerPostUpdater/` | Oppdatering (hjelpeprogram, siden appen er i sandkassen) |
| `*View.swift`, `*Views.swift` | Skjermbildene |

## Android og webmail

- [`android/`](android/): SentIQ for Android. Se [android/README.md](android/README.md).
- [`webmail/`](webmail/): SentIQ Web, en webmail-versjon av appen. Se [webmail/README.md](webmail/README.md).
