#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail
umask 077
# ==========================================
#WiFi Configurator per chromecast 1 versione
#A free, open-source Android Termux tool to configure 
#Google Cast devices on Wi-Fi networks using the Eureka
#setup protocol. 
# ==========================================
VERSION="1.0"
echo "=========================================="
echo "WiFi Configurator"
echo "v$VERSION"
echo "=========================================="
echo
# ------------------------------------------
# 1. Verifica ambiente Termux
# ------------------------------------------
if [ ! -d "/data/data/com.termux/files/usr" ]; then
echo "ERRORE: questo programma richiede Termux."
exit 1
fi
if ! command -v pkg >/dev/null 2>&1; then
echo "ERRORE: gestore pacchetti Termux non disponibile."
exit 1
fi
# ------------------------------------------
# 2. Installazione requisiti
# ------------------------------------------
echo "[1/6] Verifica software necessario..."
pkg update -y
for package in curl jq openssl coreutils; do
if ! dpkg -s "$package" >/dev/null 2>&1; then
echo "Installazione $package..."
pkg install -y "$package"
fi
done
echo "Requisiti installati."
echo
# ------------------------------------------
# 3. Acquisizione parametri
# ------------------------------------------
echo "[2/6] Configurazione dispositivo"
echo
read -r -p "Indirizzo IP Chromecast: " IP
read -r -p "Nome rete Wi-Fi (SSID): " SSID
read -r -s -p "Password Wi-Fi: " PASS
echo
if [[ -z "$IP" || -z "$SSID" || -z "$PASS" ]]; then
echo "ERRORE: tutti i parametri sono obbligatori."
exit 1
fi
if [[ ! "$IP" =~ ^[0-9a-fA-F:.]+$ ]]; then
echo "ERRORE: indirizzo IP non valido."
exit 1
fi
BASE="https://$IP:8443"
# ------------------------------------------
# 4. Area temporanea protetta
# ------------------------------------------
WORK=$(mktemp -d "$HOME/.wifi-config.XXXXXX")
cleanup() {
unset PASS ENC
rm -rf "$WORK"
}
trap cleanup EXIT
CURL=(curl -sS -k --tlsv1.2 --tls-max 1.2)
# ------------------------------------------
# 5. Recupero chiave pubblica RSA
# ------------------------------------------
echo
echo "[3/6] Recupero chiave RSA..."
"${CURL[@]}" "$BASE/setup/eureka_info" \
-o "$WORK/info.json"
jq -e '.public_key' "$WORK/info.json" >/dev/null || {
echo "ERRORE: chiave pubblica non disponibile."
exit 1
}
jq -r '.public_key' "$WORK/info.json" > "$WORK/key.txt"
# Accetta PEM oppure chiave DER codificata Base64
if grep -q 'BEGIN PUBLIC KEY\|BEGIN RSA PUBLIC KEY' "$WORK/key.txt"; then
cp "$WORK/key.txt" "$WORK/public.pem"
else
base64 -d "$WORK/key.txt" > "$WORK/key.der" || {
echo "ERRORE: formato chiave non riconosciuto."
exit 1
}
if ! openssl pkey -pubin -inform DER \
-in "$WORK/key.der" \
-pubout -out "$WORK/public.pem" 2>/dev/null; then
openssl rsa -RSAPublicKey_in -inform DER \
-in "$WORK/key.der" \
-pubout -out "$WORK/public.pem" 2>/dev/null || {
echo "ERRORE: impossibile convertire la chiave RSA."
exit 1
}
fi
fi
echo "Chiave RSA acquisita."
# ------------------------------------------
# 6. Scansione reti Wi-Fi
# ------------------------------------------
echo
echo "[4/6] Ricerca rete Wi-Fi..."
"${CURL[@]}" -X POST "$BASE/setup/scan_wifi" \
-o "$WORK/scan-start.json"
FOUND=0
for i in {1..15}; do
sleep 2
"${CURL[@]}" "$BASE/setup/scan_results" \
-o "$WORK/scan.json"
if jq -e --arg ssid "$SSID" \
'[.ap_list[]? | select(.ssid == $ssid)] | length > 0' \
"$WORK/scan.json" >/dev/null; then
FOUND=1
break
fi
done
if [[ "$FOUND" -ne 1 ]]; then
echo "ERRORE: rete Wi-Fi non trovata."
exit 1
fi
# Selezione access point con segnale migliore
AP=$(jq -cer --arg ssid "$SSID" \
'[.ap_list[] | select(.ssid == $ssid)]
| sort_by(.signal_level) | last' \
"$WORK/scan.json")
BSSID=$(jq -er '.bssid' <<< "$AP")
SIGNAL=$(jq -er '.signal_level' <<< "$AP")
AUTH=$(jq -er '.wpa_auth' <<< "$AP")
CIPHER=$(jq -er '.wpa_cipher' <<< "$AP")
echo
echo "Rete individuata:"
echo "SSID: $SSID"
echo "BSSID: $BSSID"
echo "Segnale: $SIGNAL dBm"
# ------------------------------------------
# 7. Cifratura password
# ------------------------------------------
echo
echo "[5/6] Cifratura credenziali..."
printf '%s' "$PASS" |
openssl pkeyutl -encrypt \
-pubin \
-inkey "$WORK/public.pem" \
-out "$WORK/encrypted.bin"
unset PASS
ENC=$(base64 < "$WORK/encrypted.bin" | tr -d '\n')
jq -n \
--arg ssid "$SSID" \
--arg bssid "$BSSID" \
--arg enc "$ENC" \
--argjson signal "$SIGNAL" \
--argjson auth "$AUTH" \
--argjson cipher "$CIPHER" \
'{
ssid:$ssid,
bssid:$bssid,
signal_level:$signal,
wpa_auth:$auth,
wpa_cipher:$cipher,
enc_passwd:$enc
}' > "$WORK/connect.json"
unset ENC
echo "Credenziali cifrate."
# ------------------------------------------
# 8. Invio configurazione Wi-Fi
# ------------------------------------------
echo
echo "[6/6] Invio configurazione..."
HTTP=$("${CURL[@]}" \
-o "$WORK/connect-response.json" \
-w '%{http_code}' \
-H "Content-Type: application/json" \
-d @"$WORK/connect.json" \
"$BASE/setup/connect_wifi")
if [[ ! "$HTTP" =~ ^2 ]]; then
echo "ERRORE: invio credenziali fallito."
echo "HTTP: $HTTP"
cat "$WORK/connect-response.json"
exit 1
fi
echo "Credenziali inviate."
# ------------------------------------------
# 9. Salvataggio configurazione
# ------------------------------------------
echo
echo "Salvataggio configurazione..."
HTTP=$("${CURL[@]}" \
-o "$WORK/save-response.json" \
-w '%{http_code}' \
-H "Content-Type: application/json" \
-d '{"keep_hotspot_until_connected":true}' \
"$BASE/setup/save_wifi")
if [[ ! "$HTTP" =~ ^2 ]]; then
echo "ERRORE: salvataggio configurazione fallito."
echo "HTTP: $HTTP"
cat "$WORK/save-response.json"
exit 1
fi
# ------------------------------------------
# 10. Fine
# ------------------------------------------
echo
echo "=========================================="
echo "CONFIGURAZIONE INVIATA!"
echo "=========================================="
echo
echo "Il dispositivo sta tentando di collegarsi"
echo "alla rete Wi-Fi selezionata."
echo
echo "Verificare la connessione del dispositivo."
echo