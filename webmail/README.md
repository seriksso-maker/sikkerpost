# MailPulse Web

Webmail-versjonen av MailPulse. Du åpner den i nettleseren (Mac, PC, mobil) og leser e-posten din
fra Gmail, Domeneshop, iCloud, Outlook og andre som støtter IMAP/SMTP.

**Utviklet av: Grøtbekklia AS**

## Hva den kan

- Flere kontoer, «Alle innbokser» og «Alle uleste»
- Samtalevisning (svar grupperes sammen)
- Les, svar, svar alle, videresend (med vedlegg), rask svar, angre sending
- Vedlegg: legg ved (dra inn eller velg), last ned
- Flytt, arkiver, slett, stjerne, merk lest/ulest, dra e-post til mappe, høyreklikkmeny
- Mapper: lag, gi nytt navn, slett (høyreklikk i mappelisten)
- Lokalt spamfilter som lærer når du flytter e-post til og fra søppelpost (ingen sky-AI)
- Bilder i e-post blokkeres til du sier ja (hindrer sporing), per e-post, avsender eller domene
- Merke for bekreftet avsender (DMARC/DKIM) og advarsel ved mulig forfalskning
- 8 utseender som i Mac-appen: Ren Mac, Tett, Mørk, Klassisk, Skog, Sand, Natt, Outlook
- Ikonrad som kan skjules, oppstartsbilde, tastatursnarveier (r, f, n, e, Delete, piltaster, ⌘F)
- Fungerer på mobil (én rute om gangen)

## Sikkerhet

- **Hovedpassord:** Første gang lager du et hovedpassord. Av det lages en krypteringsnøkkel (scrypt) som bare
  finnes i minnet mens du er logget inn. Kontoer, app-passord og spamfilter lagres kryptert (AES-256-GCM).
  Glemmer du hovedpassordet, må du slette `data/` og legge inn kontoene på nytt.
- **HTTPS:** Skal alltid brukes utenfor din egen maskin (Fly.io ordner dette automatisk).
- **Økt:** Informasjonskapselen er HttpOnly, SameSite=Strict og Secure over HTTPS. Du logges ut etter 2 timer uten bruk.
- **E-post vises i en lukket ramme** uten JavaScript, og eksterne bilder er blokkert til du tillater dem.
- **Gjetting av passord bremses** etter 5 feil.
- **Første oppsett** kan bare gjøres fra selve maskinen, eller med en hemmelig oppsettskode (`SETUP_TOKEN`).
- Til tilkobling med e-postserverne kreves TLS 1.2 eller nyere.

## Kjøre på Fly.io med post.eriksson.no (anbefalt)

Koster omtrent 35–40 kr i måneden (liten maskin + 1 GB lagring).

1. Lag konto på <https://fly.io> og installer verktøyet: `brew install flyctl`, så `fly auth login`.
2. I Terminal, gå til denne mappen (`cd sikkerpost/webmail`) og kjør:
   ```
   fly launch --no-deploy --copy-config
   fly volumes create mailpulse_data --region arn --size 1
   fly secrets set SETUP_TOKEN=en-lang-hemmelig-kode-du-finner-på
   fly deploy
   ```
3. Egen adresse: `fly certs add post.eriksson.no`. Fly viser hva som skal legges inn i DNS.
4. Hos **Domeneshop**: Logg inn → Domener → eriksson.no → DNS-pekere → Legg til:
   - Vert: `post`, Type: `CNAME`, Data: `mailpulse-eriksson.fly.dev` (navnet Fly ga appen)
5. Vent noen minutter, sjekk med `fly certs show post.eriksson.no`, og åpne <https://post.eriksson.no>.
6. Første gang: skriv oppsettskoden og lag hovedpassordet. Legg så til kontoene dine.

Oppdatere senere: `git pull` og `fly deploy`.

## Kjøre på egen Mac

Krever Node.js 20 eller nyere (`brew install node`).

```
cd sikkerpost/webmail
npm install
npm start
```

Åpne <http://127.0.0.1:8080>. Som standard er den bare tilgjengelig fra selve Mac-en.
Vil du nå den fra mobilen, bruk [Tailscale](https://tailscale.com): `tailscale serve --bg 8080` gir en
privat HTTPS-adresse som bare dine egne enheter kommer til.

## Innstillinger (miljøvariabler)

| Variabel | Standard | Betyr |
|---|---|---|
| `PORT` | 8080 | Port |
| `HOST` | 127.0.0.1 | Hvem som kan koble til (0.0.0.0 = alle, bare bak HTTPS) |
| `DATA_DIR` | ./data | Hvor de krypterte filene lagres |
| `SETUP_TOKEN` | – | Kode som kreves for første oppsett fra nett |
| `TRUST_PROXY` | – | Sett til 1 bak Fly.io eller annen HTTPS-proxy |
| `SESSION_IDLE_MINUTES` | 120 | Automatisk utlogging |

## App-passord

- **Gmail:** Slå på totrinnsbekreftelse, gå til <https://myaccount.google.com/apppasswords> og lag et app-passord.
- **iCloud:** <https://account.apple.com> → Logg på og sikkerhet → App-spesifikke passord.
- **Domeneshop:** Bruk passordet for e-postkontoen (IMAP `imap.domeneshop.no` 993, SMTP `smtp.domeneshop.no` 587).

## Teknisk

Node.js-server (`server.js`, `lib/`) med [imapflow](https://imapflow.com), nodemailer og mailparser.
Nettsiden (`public/`) er ren HTML/CSS/JavaScript uten byggesteg.
