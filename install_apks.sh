#!/data/data/com.termux/files/usr/bin/bash

SRC="/storage/emulated/0/download/ADM"
TMP="/data/local/tmp/apks"
# Telegram credentials come from ~/.apk_installer.env (BOT_TOKEN=..., CHAT_ID=...) or the environment
[ -f "$HOME/.apk_installer.env" ] && . "$HOME/.apk_installer.env"
: "${BOT_TOKEN:?set BOT_TOKEN in ~/.apk_installer.env}"
: "${CHAT_ID:?set CHAT_ID in ~/.apk_installer.env}"
BATCH=4
RESF="$HOME/.apk_results"
: > "$RESF"
termux-wake-lock 2>/dev/null

mapfile -d '' files < <(find "$SRC" -maxdepth 1 -iname "*.apk" -print0)
if [ ${#files[@]} -eq 0 ]; then echo "فایلی نیست"; termux-wake-unlock 2>/dev/null; exit 0; fi

q() { local s=${1//\'/\'\\\'\'}; printf "'%s'" "$s"; }

# ۱) اطلاعات apk ها (لوکال)
echo "در حال خواندن اطلاعات ${#files[@]} فایل..."
declare -A PKG VNAME VCODE
for i in "${!files[@]}"; do
  line=$(aapt dump badging "${files[$i]}" 2>/dev/null | grep -m1 "^package:")
  PKG[$i]=$(grep -oE " name='[^']*'" <<<"$line" | head -1 | sed -E "s/ name='(.*)'/\1/")
  VNAME[$i]=$(grep -oE " versionName='[^']*'" <<<"$line" | head -1 | sed -E "s/ versionName='(.*)'/\1/")
  VCODE[$i]=$(grep -oE " versionCode='[0-9]+'" <<<"$line" | head -1 | sed -E "s/ versionCode='([0-9]+)'/\1/")
done

# ۲) نسخه‌ی اپ‌های نصب‌شده
echo "در حال گرفتن لیست اپ‌های نصب‌شده..."
declare -A INST
inst=""
for t in 1 2 3 4 5 6; do
  inst=$(timeout 40 rish -c "pm list packages --show-versioncode --user 0" < /dev/null 2>&1)
  grep -q "^package:" <<<"$inst" && break
  echo "  تلاش $t ناموفق، دوباره..."
  sleep 3
done
while IFS= read -r l; do
  if [[ $l =~ ^package:([^[:space:]]+)[[:space:]]+versionCode:([0-9]+) ]]; then
    INST[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
  fi
done <<<"$inst"
[ ${#INST[@]} -eq 0 ] && echo "هشدار: لیست خالیه، همه نصب می‌شن"

# ۳) تصمیم
skipidx=(); instidx=()
for i in "${!files[@]}"; do
  cur=${INST[${PKG[$i]}]:-}
  c=${VCODE[$i]}
  if [[ -n $cur && $c =~ ^[0-9]+$ && $c -le $cur ]]; then skipidx+=("$i"); else instidx+=("$i"); fi
done

# ۳.۵) چک دوم: versionCode کمتر ولی versionName بالاتر؟ (مشکوک)
declare -A INSTVN SUS
cand=()
for i in "${skipidx[@]}"; do
  cur=${INST[${PKG[$i]}]}
  [[ ${VCODE[$i]} -lt $cur ]] && cand+=("$i")
done
if [ ${#cand[@]} -gt 0 ]; then
  echo "چک versionName برای ${#cand[@]} فایل..."
  s=""
  for i in "${cand[@]}"; do
    s+="echo \"VN|$i|\$(dumpsys package ${PKG[$i]} | grep -m1 versionName=)\"; "
  done
  out=""
  for t in 1 2 3 4 5; do
    out=$(timeout 60 rish -c "$s" < /dev/null 2>&1)
    grep -q '^VN|' <<<"$out" && break
    sleep 3
  done
  while IFS= read -r l; do
    [[ $l == VN\|* ]] || continue
    IFS='|' read -r _ k v <<<"$l"
    v=${v#*versionName=}; v=${v//[[:space:]]/}
    INSTVN[$k]=$v
  done <<<"$out"
fi
newskip=()
for i in "${skipidx[@]}"; do
  vi=${INSTVN[$i]:-}
  if [ -n "$vi" ] && [ "$vi" != "${VNAME[$i]}" ] && \
     [ "$(printf '%s\n%s\n' "$vi" "${VNAME[$i]}" | sort -V | tail -1)" = "${VNAME[$i]}" ]; then
    SUS[$i]=1
  else
    newskip+=("$i")
  fi
done
skipidx=("${newskip[@]}")

TOTAL=${#instidx[@]}
echo "برای نصب: $TOTAL | از قبل بروز: ${#skipidx[@]} | مشکوک (بررسی دستی): ${#SUS[@]}"

# ۴) پاک کردن فایل‌های از قبل بروز
if [ ${#skipidx[@]} -gt 0 ]; then
  s=""
  for i in "${skipidx[@]}"; do s+="rm -f $(q "${files[$i]}"); "; done
  for t in 1 2 3 4 5; do
    out=$(timeout 40 rish -c "${s}echo DELOK" < /dev/null 2>&1)
    grep -q DELOK <<<"$out" && break
    sleep 3
  done
fi

# ۵) گزارش
send_telegram() {
  curl -s -X POST "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
    -d chat_id="${CHAT_ID}" --data-urlencode text="$1"
}
flush_chunk() {
  [ -z "$CHUNK" ] && return
  resp=$(send_telegram "$CHUNK")
  grep -q '"ok":true' <<<"$resp" || echo "خطا در ارسال تلگرام: $resp"
  CHUNK=""
}
add_to_chunk() {
  if [ $(( ${#CHUNK} + ${#1} )) -gt 3500 ]; then flush_chunk; fi
  CHUNK="${CHUNK}${1}
"
}

FINISHED=0
finish() {
  [ "$FINISHED" -eq 1 ] && return
  FINISHED=1
  declare -A RES
  while IFS= read -r l; do
    [ -z "$l" ] && continue
    IFS='|' read -r _ k v <<<"$l"
    RES[$k]=$v
  done < "$RESF"

  CHUNK="📦 گزارش نصب APK ها — $(date '+%Y-%m-%d %H:%M')
"
  for i in "${!files[@]}"; do
    base=$(basename "${files[$i]}")
    cur=${INST[${PKG[$i]}]:-}
    r=${RES[$i]:-}
    if [ -e "${files[$i]}" ]; then deleted="خیر ❌"; else deleted="بله ✅"; fi
    if [ -n "${SUS[$i]:-}" ]; then
      status="⚠️ بررسی دستی: versionCode فایل کمتره (${VCODE[$i]} < $cur) ولی versionName فایل بالاتره (نصب: ${INSTVN[$i]}، فایل: ${VNAME[$i]})"
    elif [[ -n $cur && ${VCODE[$i]} =~ ^[0-9]+$ && ${VCODE[$i]} -le $cur ]]; then
      status="از قبل بروز است (نصب: $cur، فایل: ${VCODE[$i]}) ⏭"
    elif [[ $r == *Success* ]]; then status="نصب شد ✅"
    elif [[ $r == *DOWNGRADE* ]]; then status="نسخه جدیدتر قبلا نصب بود ⏭"
    elif [[ $r == *INCOMPATIBLE* ]]; then status="خطای امضا (نیاز به حذف نسخه قبلی)"
    elif [ -z "$r" ]; then status="پردازش نشد / نتیجه نرسید"
    else status="خطا: ${r:0:200}"
    fi
    add_to_chunk "🔹 $base
   پکیج: ${PKG[$i]:-نامشخص}
   نسخه: ${VNAME[$i]:-نامشخص}
   وضعیت: $status
   فایل پاک شد: $deleted"
  done

  remaining=$(find "$SRC" -maxdepth 1 -iname "*.apk" -printf '%f\n')
  if [ -z "$remaining" ]; then
    add_to_chunk "📁 فایل‌های باقی‌مانده در ADM: (خالی)"
  else
    add_to_chunk "📁 فایل‌های باقی‌مانده در ADM:
$remaining"
  fi
  flush_chunk
  termux-wake-unlock 2>/dev/null
  echo "پردازش تمام شد."
}
trap 'echo; echo "متوقف شد؛ گزارش جزئی ارسال می‌شه..."; finish; exit 130' INT TERM

# ۶) نصب (دسته‌ای، با پیشرفت زنده)
run_batch() {
  local s="mkdir -p $TMP; " i f t
  for i in "${batch[@]}"; do
    f=${files[$i]}; t="$TMP/$i.apk"
    s+="cp $(q "$f") $t && { r=\$(pm install -r --user 0 $t 2>&1 | tr '\n' ' '); } || r=CPFAIL; "
    s+="echo \"RESULT|$i|\$r\"; "
    s+="case \"\$r\" in *Success*|*DOWNGRADE*) rm -f $(q "$f");; esac; "
    s+="rm -f $t; "
  done
  timeout 180 rish -c "$s" < /dev/null 2>&1 | while IFS= read -r l; do
    if [[ $l == RESULT\|* ]]; then
      echo "$l" >> "$RESF"
      IFS='|' read -r _ k v <<<"$l"
      n=$(wc -l < "$RESF")
      echo "[$n/$TOTAL] ${files[$k]##*/} → ${v:0:60}"
    elif grep -qiE "request timeout|not running" <<<"$l"; then
      echo "  ⏳ اتصال Shizuku قطع/کنده، دور بعد دوباره..."
    fi
  done
}

for round in 1 2 3 4; do
  pending=()
  for i in "${instidx[@]}"; do
    grep -q "^RESULT|$i|" "$RESF" || pending+=("$i")
  done
  [ ${#pending[@]} -eq 0 ] && break
  echo "--- دور $round: ${#pending[@]} فایل مونده ---"
  for ((s=0; s<${#pending[@]}; s+=BATCH)); do
    batch=("${pending[@]:s:BATCH}")
    run_batch
  done
  sleep 2
done

finish
