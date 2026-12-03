#!/usr/bin/env bash
# Своя цепочка подписи для oneir: корень -> (CA приложений, CA профилей) -> ключи.
# Запуск: TREE=/mnt/ohos/OpenHarmont7 ./gen-oneir-keys.sh [каталог_вывода]
# Требуется java. Пароль задаётся через ONEIR_PWD (по умолчанию спросит).
set -euo pipefail

TREE=${TREE:?укажи TREE=<корень дерева>}
OUT=${1:-$HOME/keys/oneir}
TOOL=${TOOL:-$TREE/developtools/hapsigner/hapsigntool/hap_sign_tool/build/libs/hap-sign-tool.jar}
[ -f "$TOOL" ] || TOOL=$(find "$TREE/developtools/hapsigner" -name 'hap-sign-tool*.jar' | head -1)
[ -f "$TOOL" ] || { echo "нет hap-sign-tool.jar"; exit 1; }
TPL=$TREE/developtools/hapsigner/autosign/UnsgnedReleasedProfileTemplate.json
[ -f "$TPL" ] || { echo "нет $TPL"; exit 1; }

if [ -z "${ONEIR_PWD:-}" ]; then read -rsp "Пароль для ключей: " ONEIR_PWD; echo; fi
mkdir -p "$OUT"; cd "$OUT"
KS=oneir.p12
S="java -jar $TOOL"
P=(-keyPwd "$ONEIR_PWD" -keystorePwd "$ONEIR_PWD" -keystoreFile "$KS")
ALG=(-keyAlg ECC -keySize NIST-P-256 -signAlg SHA256withECDSA)

ROOT_SUBJ="C=SG,O=oneir,OU=oneir,CN=oneir Root CA"
APPCA_SUBJ="C=SG,O=oneir,OU=oneir,CN=oneir Application Signature Service CA"
PRFCA_SUBJ="C=SG,O=oneir,OU=oneir,CN=oneir Profile Signature Service CA"
APP_SUBJ="C=SG,O=oneir,OU=oneir,CN=oneir Application Release"
PRF_SUBJ="C=SG,O=oneir,OU=oneir,CN=oneir Profile Release"

for a in oneir-root oneir-app-ca oneir-profile-ca oneir-app oneir-profile; do
  $S generate-keypair -keyAlias "$a" -keyAlg ECC -keySize NIST-P-256 "${P[@]}"
done

# Корень (самоподписанный)
$S generate-ca -keyAlias oneir-root -subject "$ROOT_SUBJ" -validity 7300 \
  -outFile root-ca.cer -basicConstraintsPathLen 0 "${ALG[@]}" "${P[@]}" \
  -issuerKeyPwd "$ONEIR_PWD"

# Промежуточные CA
$S generate-ca -keyAlias oneir-app-ca -subject "$APPCA_SUBJ" -issuer "$ROOT_SUBJ" \
  -issuerKeyAlias oneir-root -issuerKeyPwd "$ONEIR_PWD" -validity 7300 \
  -outFile app-ca.cer -basicConstraintsPathLen 0 "${ALG[@]}" "${P[@]}"
$S generate-ca -keyAlias oneir-profile-ca -subject "$PRFCA_SUBJ" -issuer "$ROOT_SUBJ" \
  -issuerKeyAlias oneir-root -issuerKeyPwd "$ONEIR_PWD" -validity 7300 \
  -outFile profile-ca.cer -basicConstraintsPathLen 0 "${ALG[@]}" "${P[@]}"

# Конечные сертификаты (цепочкой)
$S generate-app-cert -keyAlias oneir-app -issuer "$APPCA_SUBJ" \
  -issuerKeyAlias oneir-app-ca -issuerKeyPwd "$ONEIR_PWD" -subject "$APP_SUBJ" \
  -validity 3650 -outForm certChain -rootCaCertFile root-ca.cer -subCaCertFile app-ca.cer \
  -outFile app-release.cer -signAlg SHA256withECDSA "${P[@]}"
$S generate-profile-cert -keyAlias oneir-profile -issuer "$PRFCA_SUBJ" \
  -issuerKeyAlias oneir-profile-ca -issuerKeyPwd "$ONEIR_PWD" -subject "$PRF_SUBJ" \
  -validity 3650 -outForm certChain -rootCaCertFile root-ca.cer -subCaCertFile profile-ca.cer \
  -outFile profile-release.cer -signAlg SHA256withECDSA "${P[@]}"

# Профиль SceneBoard: release, system_core, hos_system_app, сертификат приложения внутри
APP_LEAF=$(awk '/BEGIN CERT/{n++} n==1' app-release.cer)
python3 - "$TPL" sceneboard-profile.json "$APP_LEAF" <<'PY'
import json, sys
tpl, out, cert = sys.argv[1], sys.argv[2], sys.argv[3]
p = json.load(open(tpl))
p["type"] = "release"
bi = p["bundle-info"]
bi["bundle-name"] = "com.ohos.sceneboard"
bi["apl"] = "system_core"
bi["app-feature"] = "hos_system_app"
bi["distribution-certificate"] = cert.strip() + "\n"
bi.pop("development-certificate", None)
p.pop("debug-info", None)
json.dump(p, open(out, "w"), indent=2, ensure_ascii=False)
PY

$S sign-profile -mode localSign -keyAlias oneir-profile -keyPwd "$ONEIR_PWD" \
  -profileCertFile profile-release.cer -inFile sceneboard-profile.json \
  -signAlg SHA256withECDSA -keystoreFile "$KS" -keystorePwd "$ONEIR_PWD" \
  -outFile sceneboard.p7b

cat > sign.conf <<EOF
KEY_ALIAS="oneir-app"
KEY_PWD="$ONEIR_PWD"
KEYSTORE_PWD="$ONEIR_PWD"
EOF
chmod 600 sign.conf "$KS"

# Для hap-builder: ровно по одному *.p12, *.cer, *.p7b в каталоге
mkdir -p ca && mv root-ca.cer app-ca.cer profile-ca.cer profile-release.cer ca/

echo
echo "Готово: $OUT"
echo "  oneir.p12, app-release.cer, sceneboard.p7b, sign.conf -> для --key oneir"
echo "  ca/root-ca.cer        -> в trusted_root_ca.json"
echo "  ca/profile-release.cer, app-release.cer -> в trusted_apps_sources.json"
echo "Отпечаток для install_list_capability.json (SHA-256 сертификата приложения):"
awk '/BEGIN CERT/{n++} n==1' app-release.cer | openssl x509 -noout -fingerprint -sha256 \
  | cut -d= -f2 | tr -d ':'
