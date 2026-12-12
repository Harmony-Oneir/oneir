#!/bin/bash
# Сборка произвольной цели по схеме tests/make.sh: свой out-каталог,
# граф GN строится от выбранной цели (--root-target), собирается только она.
#
#   ./oneir/make.sh                     — oneir:atm (по умолчанию)
#   ./oneir/make.sh sa_main             — цель из oneir/BUILD.gn
#   ./oneir/make.sh tests:all           — цель из другого каталога (= //tests:all)
#   ./oneir/make.sh //base/x/y:z        — полная метка GN
#   ./oneir/make.sh base/x/y            — каталог без имени (= //base/x/y:y)
#   ./oneir/make.sh --out out/atm atm   — отдельный out-каталог
#   ./oneir/make.sh -j 4 atm            — число параллельных задач (или JOBS=4)
#   ./oneir/make.sh --list              — показать цели в //oneir
#   ./oneir/make.sh --reload ...        — заново прогнать loader (build_configs)
set -e
T=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$T")
OUT=out/oneir
GN=prebuilts/build-tools/linux-x86/bin/gn
NINJA=prebuilts/build-tools/linux-x86/bin/ninja
# Сколько ГБ RAM закладывать на одну задачу компиляции (можно переопределить)
GB_PER_JOB=${GB_PER_JOB:-2}
export PATH=/home/openharmony/prebuilts/python/linux-x86/current/bin:/home/openharmony/prebuilts/build-tools/common/nodejs/node-v18.20.1-linux-x64/bin:$PATH
python3 --version
python3 -c "import yaml" 2>/dev/null || python3 -m pip install pyyaml

cd "$ROOT"

RELOAD=0
LIST=0
while [ $# -gt 0 ]; do
  case "$1" in
    --reload) RELOAD=1; shift ;;
    --list)   LIST=1; shift ;;
    --out)    OUT=$2; shift 2 ;;
    -j)       JOBS=$2; shift 2 ;;
    -j*)      JOBS=${1#-j}; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) break ;;
  esac
done
TARGET=${1:-atm}

# Метка GN: "atm" -> //oneir:atm, "tests:all" -> //tests:all, "//a/b:c" как есть
case "$TARGET" in
  //*)  LABEL=$TARGET ;;
  *:*)  LABEL=//$TARGET ;;
  */*)  LABEL=//$TARGET ;;
  *)    LABEL=//oneir:$TARGET ;;
esac
# "//a/b" без имени цели означает //a/b:b
[[ "$LABEL" == *:* ]] || LABEL="$LABEL:${LABEL##*/}"
# Имя для ninja — метка без "//"
NINJA_TARGET=${LABEL#//}

# --- Ресурсы: учитываем лимиты cgroup (docker --memory / --cpus), а не только хост ---
CPUS=$(nproc)
MEM_KB=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
CG_LIMIT=""
if [ -r /sys/fs/cgroup/memory.max ]; then                       # cgroup v2
  CG_LIMIT=$(cat /sys/fs/cgroup/memory.max)
elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then   # cgroup v1
  CG_LIMIT=$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes)
fi
if [[ "$CG_LIMIT" =~ ^[0-9]+$ ]] && [ $(( CG_LIMIT / 1024 )) -lt "$MEM_KB" ]; then
  MEM_KB=$(( CG_LIMIT / 1024 ))
fi
MEM_GB=$(( MEM_KB / 1024 / 1024 ))

if [ -z "$JOBS" ]; then
  JOBS=$(( MEM_GB / GB_PER_JOB ))
  [ "$JOBS" -lt 1 ] && JOBS=1
  [ "$JOBS" -gt "$CPUS" ] && JOBS=$CPUS
fi

# build_configs генерирует loader; общий с tests, делаем один раз (или с --reload)
if [ ! -d out/sdk/build_configs ] || [ "$RELOAD" = 1 ]; then
  nice -n 19 ./build.sh --product-name oneir --no-prebuilt-sdk --skip-partlist-check \
             --load-test-config false --build-only-load
fi

mkdir -p "$OUT"
# свой args.gn, если есть, иначе тот же, что у tests
if [ -f "$T/args.gn" ]; then ARGS="$T/args.gn"; else ARGS="$ROOT/tests/args.gn"; fi
cp "$ARGS" "$OUT/args.gn"

# флаги продукта (features из config.json) — как их передаёт GN штатный build.sh
FEATURES=out/preloader/oneir/features.json
if [ -f "$FEATURES" ]; then
  echo "# --- features продукта из $FEATURES ---" >> "$OUT/args.gn"
  jq -r '(.features // .) | to_entries[]
         | select(.value | type == "boolean" or type == "number" or type == "string")
         | "\(.key) = \(.value | tojson)"' "$FEATURES" >> "$OUT/args.gn"
fi

ln -sfn "$ROOT/out/sdk/build_configs" "$OUT/build_configs"

if [ "$LIST" = 1 ]; then
  $GN gen "$OUT" --root-target=//oneir:all > /dev/null
  $GN ls "$OUT" "//oneir:*"
  exit 0
fi

echo "==> $LABEL  (out: $OUT)"
echo "==> ninja -j$JOBS -l$CPUS  (CPU: $CPUS, доступно RAM: ${MEM_GB} ГБ, ${GB_PER_JOB} ГБ/задачу)"
$GN gen "$OUT" --root-target="$LABEL"

# Низкий приоритет CPU и диска — система остаётся отзывчивой во время сборки
PRIO="nice -n 19"
command -v ionice >/dev/null && PRIO="$PRIO ionice -c3"
$PRIO $NINJA -w dupbuild=warn -j"$JOBS" -l"$CPUS" -C "$OUT" "$NINJA_TARGET"
