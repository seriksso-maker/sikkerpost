#!/bin/bash
# Røyktest i emulator: appen starter, og et innloggingsforsøk mot Gmail med feil passord
# gir en forståelig feilmelding (prøver dermed ekte IMAP over TLS i den ferdige, krympede APK-en).
set -u
cd "$(dirname "$0")"
APK=../SentIQ-Android.apk
fail() { echo "::error::$1"; adb logcat -d | grep -A40 "FATAL EXCEPTION" | head -80; adb exec-out screencap -p > skjerm.png; exit 1; }
dump() { sleep "$1"; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1; }

adb install -r "$APK" || fail "Installasjon feilet"
adb logcat -c
adb shell am start -n no.steinar.mailpulse/.MainActivity
dump 15
python3 ui.py texts ui.xml
grep -q "Velkommen til SentIQ" ui.xml || fail "Startskjermen kom ikke opp"

python3 ui.py tap ui.xml "E-postadresse" || fail "Fant ikke e-postfeltet"
adb shell input text "mailpulse.roeyktest@gmail.com"
adb shell input keyevent 4
dump 3
python3 ui.py texts ui.xml
python3 ui.py tap ui.xml "App-passord" || fail "Fant ikke passordfeltet"
adb shell input text "abcdabcdabcdabcd"
adb shell input keyevent 4
dump 3
python3 ui.py texts ui.xml
python3 ui.py tap ui.xml "Koble til" || fail "Fant ikke Koble til"
for i in 1 2 3 4 5 6; do
  dump 8
  if grep -qE "Feil brukernavn eller passord|app-passord" ui.xml && ! grep -q "Kobler til" ui.xml; then break; fi
done
python3 ui.py texts ui.xml
adb exec-out screencap -p > skjerm.png
adb logcat -d | grep -A40 "FATAL EXCEPTION" && fail "Appen krasjet"
grep -q "Feil brukernavn eller passord" ui.xml || fail "Fikk ikke forventet feilmelding fra Gmail"
echo "Røyktest OK: appen startet og snakket med Gmail over IMAP."
