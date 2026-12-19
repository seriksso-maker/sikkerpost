# SentIQ for Android

Egen Android-app med SentIQ-utseendet. Kobler seg rett til e-postkontoene dine (IMAP/SMTP), uten noen server i mellom.

## Installere på telefonen

1. Åpne denne lenken på Android-telefonen:
   https://github.com/seriksso-maker/sikkerpost/releases/download/android-siste/SentIQ-Android.apk
2. Telefonen laster ned `SentIQ-Android.apk`. Trykk på den når nedlastingen er ferdig.
3. Første gang spør telefonen om du vil tillate installasjon fra nettleseren («ukjente apper»).
   Trykk **Innstillinger**, slå på **Tillat fra denne kilden**, og gå tilbake.
4. Trykk **Installer**. Får du en advarsel fra Play Protect, trykk **Installer likevel**
   (appen er ikke fra Google Play, derfor advarselen).
5. Åpne SentIQ og legg til kontoen din.

## Kontoer

- **Gmail**: bruk et app-passord (https://myaccount.google.com/apppasswords), ikke det vanlige passordet.
- **Domeneshop**: imap.domeneshop.no (993) og smtp.domeneshop.no (587). Brukernavn er det Domeneshop oppgir for e-postkontoen.
- **Annen**: appen foreslår imap./smtp. + domenet, og serverne kan endres under «Vis serverinnstillinger».

## Oppdatere

Appen sier fra øverst i innboksen når en ny versjon finnes. Trykk «Last ned» og installer over den gamle;
kontoene og spamfilteret beholdes. Alle versjoner signeres med samme nøkkel (GitHub-secret `ANDROID_KEYSTORE_B64`),
ellers kan de ikke installeres over hverandre.

## Sikkerhet

- Bare krypterte tilkoblinger (993/465, eller 587 med påkrevd STARTTLS), og serverens sertifikat sjekkes.
- Passord krypteres med en nøkkel i telefonens Android Keystore og tas ikke med i sikkerhetskopier.
- HTML-e-post vises uten JavaScript, og bilder fra nettet lastes ikke ned før du ber om det.
- Lenker viser hvor de egentlig går før de åpnes.
- Spamfilteret (Bayes, som i Mac-appen) kjører bare på telefonen og lagrer ord som sjekksummer.

## Bygge

GitHub Actions (`.github/workflows/android.yml`) bygger ved hver push som endrer `android/`, og legger APK-en ut
på utgivelsen `android-siste`. Mac-utgivelsen `siste` røres ikke.
