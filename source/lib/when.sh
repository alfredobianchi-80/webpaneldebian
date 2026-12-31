# shellcheck shell=bash
# =============================================================================
# lib/when.sh - Calcolo della prossima esecuzione (backup e schedulazione)
# =============================================================================

# Data e ora locali -> secondi. Un'ora che non esiste (cambio dell'ora legale) vale un'ora dopo
_epoch() { date -d "$1 $2" +%s 2>/dev/null || date -d "$1 $(printf '%02d' $(( (10#${2%:*} + 1) % 24 ))):${2#*:}" +%s; }

# next_run <minutes|hours|daily|weekly|monthly> <ogni> <HH:MM> <adesso> [giorni]
# Stampa i secondi della prossima esecuzione. <giorni>: per weekly quelli della settimana
# (1 = lunedì ... 7 = domenica, separati da virgola), per monthly il giorno del mese: se il
# mese è più corto vale l'ultimo giorno
next_run() {
  local sched="$1" every="$2" at="$3" now="$4" days="${5:-}" d day noon h m t anchor last
  if [[ $sched == minutes ]]; then
    # Solo divisori di 60: cadono sempre agli stessi minuti dell'ora
    echo $(((now / (every * 60) + 1) * every * 60)); return
  fi
  h=$((10#${at%:*})); m="${at#*:}"
  if [[ $sched == hours && $((24 % every)) -ne 0 ]]; then
    # Intervallo che non divide il giorno: si conta da un'origine fissa, all'ora indicata
    anchor="$(_epoch 2026-01-01 "$at")"
    if [[ $anchor -gt $now ]]; then echo "$anchor"; else echo $((anchor + ((now - anchor) / (every * 3600) + 1) * every * 3600)); fi
    return
  fi
  # Da mezzogiorno a mezzogiorno: il cambio dell'ora non fa saltare un giorno
  noon="$(date -d "$(date -d "@$now" +%F) 12:00" +%s)"
  if [[ $sched == monthly ]]; then
    day="$(date -d "@$noon" +%Y-%m)"
    for d in 0 1 2; do
      last="$(date -u -d "$day-01 +1 month -1 day" +%d)"
      t=$((10#$days)); if [[ $t -gt $((10#$last)) ]]; then t=$((10#$last)); fi
      anchor="$(_epoch "$day-$(printf '%02d' "$t")" "$at")"
      if [[ $anchor -gt $now ]]; then echo "$anchor"; return; fi
      day="$(date -u -d "$day-01 +1 month" +%Y-%m)"
    done
    return
  fi
  if [[ $sched != hours ]]; then every=24; fi
  for d in 0 1 2 3 4 5 6 7 8; do
    day="$(date -d "@$((noon + d * 86400))" +%F)"
    if [[ $sched == weekly && ",$days," != *",$(date -d "$day 12:00" +%u),"* ]]; then continue; fi
    for ((t = h % every; t < 24; t += every)); do
      anchor="$(_epoch "$day" "$(printf '%02d:%s' "$t" "$m")")"
      if [[ $anchor -gt $now ]]; then echo "$anchor"; return; fi
    done
  done
}
