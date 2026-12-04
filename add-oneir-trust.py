#!/usr/bin/env python3
"""Дописывает корень и издателей oneir в конфиги appverify в дереве.

Запуск:
  python3 add-oneir-trust.py <TREE> <KEYS_DIR>
  например: python3 add-oneir-trust.py /mnt/ohos/OpenHarmont7 ~/keys/oneir

Меняет:
  base/security/appverify/interfaces/innerkits/appverify/config/trusted_root_ca.json
  base/security/appverify/interfaces/innerkits/appverify/config/trusted_apps_sources.json
Перед записью делает копии *.orig (один раз). Повторный запуск запись не дублирует.
"""
import json, os, re, shutil, subprocess, sys

if len(sys.argv) != 3:
    sys.exit(__doc__)
tree, keys = sys.argv[1], os.path.expanduser(sys.argv[2])
cfg = os.path.join(tree, "base/security/appverify/interfaces/innerkits/appverify/config",
                   os.environ.get("CFG_SUBDIR", "OpenHarmony"))
root_json = os.path.join(cfg, "trusted_root_ca.json")
src_json = os.path.join(cfg, "trusted_apps_sources.json")


def certs(path):
    """PEM-блоки из файла (цепочка или один сертификат)."""
    return re.findall(r"-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----",
                      open(path).read(), re.S)


def subject(pem, field="-subject"):
    out = subprocess.run(["openssl", "x509", "-noout", field, "-nameopt", "sep_comma_plus_space"],
                         input=pem, capture_output=True, text=True, check=True).stdout
    return out.split("=", 1)[1].strip()  # "subject=C=SG, O=..." -> "C=SG, O=..."


def backup(p):
    if not os.path.exists(p + ".orig"):
        shutil.copy2(p, p + ".orig")


root_pem = certs(os.path.join(keys, "ca/root-ca.cer"))[0]
app_leaf = certs(os.path.join(keys, "app-release.cer"))[0]
prf_leaf = certs(os.path.join(keys, "ca/profile-release.cer"))[0]

root_subj = subject(root_pem)
app_subj = subject(app_leaf)
app_issuer = subject(app_leaf, "-issuer")
prf_subj = subject(prf_leaf)

# 1. trusted_root_ca.json: { "<subject корня>": "<PEM>\n", ... }
backup(root_json)
roots = json.load(open(root_json))
roots[root_subj] = root_pem + "\n"
json.dump(roots, open(root_json, "w"), indent=4, ensure_ascii=False)
open(root_json, "a").write("\n")
print("trusted_root_ca.json: +", root_subj)

# 2. trusted_apps_sources.json: запись в trust-app-source по образцу существующих
backup(src_json)
src = json.load(open(src_json))
lst = src.setdefault("trust-app-source", [])
lst[:] = [e for e in lst if e.get("name") != "oneir apps"]
tmpl = dict(lst[0]) if lst else {}
entry = {**tmpl,
         "name": "oneir apps",
         "app-signing-cert": app_subj,
         "profile-signing-certificate": prf_subj,
         "profile-debug-signing-certificate": prf_subj,
         "issuer-ca": app_issuer,
         "root-ca": root_subj,
         "max-certs-path": 3,
         "critialcal-cert-extension": ["keyusage"]}
lst.append(entry)
json.dump(src, open(src_json, "w"), indent=4, ensure_ascii=False)
open(src_json, "a").write("\n")
print("trusted_apps_sources.json: + oneir apps")
print(json.dumps(entry, indent=2, ensure_ascii=False))
print("\nПроверь diff:  diff -u {0}.orig {0}".format(src_json))
