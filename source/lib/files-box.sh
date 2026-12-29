# shellcheck shell=bash
# =============================================================================
# lib/files-box.sh - Operazioni sui file, eseguite DENTRO l'ambiente isolato
# =============================================================================
# Non si lancia da solo: file-admin.sh ne passa il testo a bash dentro bwrap,
# dove esistono solo i programmi di sistema (sola lettura) e la cartella
# dell'elemento. I controlli sui percorsi qui sotto danno messaggi chiari e
# sono una seconda barriera: il limite vero è l'ambiente isolato.
#
# Argomenti: <comando> <radice> <tipo: site|logs|docker|ftp> [argomenti...]
# Limiti e valori comuni arrivano dalle variabili FB_*.
# =============================================================================
set -euo pipefail
umask 027

fail() { printf 'ERRORE: %s\n' "$*" >&2; exit 3; }

cmd="$1"; ROOT="$2"; KIND="$3"; shift 3
cd -P -- "$ROOT" || fail "cartella non accessibile"
[[ "$(pwd -P)" == "$ROOT" ]] || fail "la cartella è stata sostituita da un collegamento"
CUR="$ROOT"
PART_RE='^\.caricamento-[0-9a-f]{32}\.(part|d)$'

inside() { [[ "$1" == "$ROOT" || "$1" == "$ROOT"/* ]]; }

# Entra in una cartella indicata rispetto alla radice ("" = radice)
enter() {
  local d="${1%/}"
  [[ "$d" != /* && "/$d/" != */../* ]] || fail "percorso non ammesso"
  cd -P -- "$ROOT/$d" 2>/dev/null || fail "cartella inesistente o non accessibile: /$d"
  CUR="$(pwd -P; echo x)"; CUR="${CUR%$'\n'x}"
  inside "$CUR" || fail "la cartella /$d porta fuori da quella consentita"
}
# Nome di un elemento già presente nella cartella corrente
have() {
  [[ -n "$1" && "$1" != */* && "$1" != . && "$1" != .. ]] || fail "nome non ammesso: $1"
  [[ -e "./$1" || -L "./$1" ]] || fail "non esiste più: $1"
}
# Nome nuovo
newname() {
  [[ -n "$1" && "$1" != */* && "$1" != . && "$1" != .. && "$1" != *[[:cntrl:]]* ]] || fail "nome non ammesso: $1"
  [[ $(printf %s "$1" | wc -c) -le 255 ]] || fail "nome troppo lungo"
  [[ ! "$1" =~ ^\.caricamento- ]] || fail "nome riservato: $1"
}
# Il file compose di un'app si cambia solo dalla pagina dell'app, che lo controlla
is_compose() { [[ $KIND == docker && "$1" == "$ROOT/compose.yaml" ]]; }
no_compose() { is_compose "$CUR/$1" && fail "compose.yaml si modifica solo dalla pagina dell'app"; return 0; }
upid()  { [[ "$1" =~ ^[0-9a-f]{32}$ ]] || fail "caricamento non valido"; }
isnum() { [[ "$1" =~ ^[0-9]{1,15}$ ]] || fail "numero non valido"; }

mb() { echo "$(($1 / 1048576)) MB"; }
space_for() {   # space_for <byte>: lascia sempre liberi almeno 100 MB
  local avail; avail="$(df -B1 --output=avail . | tail -n1 | tr -d ' ')"
  [[ $(($1 + 104857600)) -le $avail ]] || fail "spazio su disco insufficiente: servono $(mb "$1"), liberi $(mb "$avail")"
}

# Permessi dei file nuovi. Siti: 640/2750 (Apache legge con il gruppo www-data).
# App Docker: 644/755; percorsi FTP: 640/750, come i file caricati via FTP. In
# entrambi il proprietario è quello della cartella che li contiene.
# Se la cartella ha ACL (account FTP liberi) chmod restringe la maschera e
# toglierebbe la scrittura a quegli account: va riportata.
fix_perms() {   # fix_perms <file o cartella>
  local acl
  if [[ $KIND != site ]]; then chown -hR --reference=. -- "$1"; fi
  find "$1" -type d -exec chmod "$FB_DMODE" {} + -o -type f -exec chmod "$FB_FMODE" {} +
  acl="$(getfacl -cds . 2>/dev/null)"   # solo le ACL ereditate dai file nuovi
  if [[ -n "$acl" ]]; then
    find "$1" -type d -exec setfacl -m m::rwx {} + -o -type f -exec setfacl -m m::rw {} +
  fi
}

# Unisce il contenuto di una cartella provvisoria a quella di destinazione.
# Ciò che non esiste viene spostato in blocco; il resto segue la scelta fatta.
N_NEW=0; N_OVER=0; N_SKIP=0; COMPOSE_SKIP=no
count_files() { find "$@" ! -type d -printf x | wc -c; }
merge() {   # merge <origine> <destinazione> <skip|overwrite>
  local src="$1" dst="$2" pol="$3" f b real batch=()
  local -a all
  mapfile -d '' -t all < <(find "$src" -mindepth 1 -maxdepth 1 -print0)
  for f in "${all[@]}"; do
    b="$dst/${f##*/}"
    if is_compose "$b"; then COMPOSE_SKIP=yes
    elif [[ ! -e "$b" && ! -L "$b" ]]; then batch+=("$f")
    elif [[ -d "$f" && -d "$b" ]]; then
      real="$(realpath -e -- "$b"; echo x)"; real="${real%$'\n'x}"
      if inside "$real"; then merge "$f" "$real" "$pol"; else N_SKIP=$((N_SKIP + $(count_files "$f"))); fi
    elif [[ $pol == overwrite && -f "$f" && ( -f "$b" || -L "$b" ) ]]; then
      if [[ ! -L "$b" ]]; then keep_mode "$b" "$f"; fi
      mv -fT -- "$f" "$b"; N_OVER=$((N_OVER + 1))
    else N_SKIP=$((N_SKIP + $(count_files "$f"))); fi
  done
  if [[ ${#batch[@]} -gt 0 ]]; then
    N_NEW=$((N_NEW + $(count_files "${batch[@]}")))
    printf '%s\0' "${batch[@]}" | xargs -0 mv -t "$dst" --
  fi
}
# Tipi di archivio che si possono decomprimere (stesso elenco in panel/modules/files/module.php)
archive_format() {
  case "${1,,}" in
    *.zip) echo zip ;;
    *.tar|*.tar.gz|*.tgz|*.tar.bz2|*.tbz2|*.tar.xz|*.txz|*.tar.zst|*.tzst) echo tar ;;
    *.gz) echo gzip ;; *.bz2) echo bzip2 ;; *.xz) echo xz ;; *.zst) echo zstd ;;
    *) return 1 ;;
  esac
}
# open_archive <archivio> <zip|tar|gzip|bzip2|xz|zstd> <cartella provvisoria> [nome del file, per gli ultimi quattro]
# Controlla il contenuto, lo estrae nella cartella provvisoria e sistema i permessi.
open_archive() {
  local p="$1" fmt="$2" t="$3" names list real sum n
  local -a dec
  case "$fmt" in
    zip)
      names="$(unzip -Z1 "$p" 2>/dev/null)" || fail "il file non è uno zip valido"
      list="$(unzip -Z "$p" 2>/dev/null)" || fail "il file non è uno zip valido"
      if grep -q '^l' <<<"$list"; then fail "lo zip contiene collegamenti simbolici: non ammessi"; fi
      if grep -qE '^[^ ]+ +[0-9.]+ +[a-z0-9]+ +[0-9]+ [TB]' <<<"$list"; then fail "lo zip è protetto da password"; fi
      # Dimensione vera: quella dichiarata nello zip può essere falsa
      real="$( { unzip -p "$p" </dev/null 2>/dev/null || true; } | head -c $((FB_MAX_EXTRACT + 1)) | wc -c)" ;;
    tar)
      # Compressione riconosciuta dal contenuto, non dal nome
      case "$(head -c 6 -- "$p" | od -An -tx1 | tr -d ' \n')" in
        1f8b*) dec=(gzip -dc) ;; 425a68*) dec=(bzip2 -dc) ;; fd377a585a00) dec=(xz -dc) ;; 28b52ffd*) dec=(zstd -dcq) ;; *) dec=(cat) ;;
      esac
      command -v "${dec[0]}" >/dev/null || fail "sul server manca il programma ${dec[0]}"
      real="$( { "${dec[@]}" <"$p" 2>/dev/null || true; } | head -c $((FB_MAX_EXTRACT + 1)) | wc -c)"
      [[ $real -le $FB_MAX_EXTRACT ]] || fail "il contenuto dell'archivio supera il massimo di $(mb "$FB_MAX_EXTRACT")"
      names="$("${dec[@]}" <"$p" 2>/dev/null | tar --quoting-style=escape -tf - 2>/dev/null)" || fail "l'archivio è danneggiato o non è valido"
      list="$("${dec[@]}" <"$p" 2>/dev/null | tar --numeric-owner --quoting-style=escape -tvf - 2>/dev/null)" || fail "l'archivio è danneggiato o non è valido"
      if grep -q '^[^d-]' <<<"$list"; then fail "l'archivio contiene collegamenti o file speciali: non ammessi"; fi
      # File con "buchi": la dimensione finale può superare quella dell'archivio
      sum=0
      while read -r _ _ n _; do   # senza awk: qui dentro non c'è (/etc/alternatives)
        [[ "$n" =~ ^[0-9]{1,15}$ ]] || fail "l'archivio è danneggiato o non è valido"
        sum=$((sum + n))
        [[ $sum -le $FB_MAX_EXTRACT ]] || fail "il contenuto dell'archivio supera il massimo di $(mb "$FB_MAX_EXTRACT")"
      done <<<"$list"
      if [[ $sum -gt $real ]]; then real="$sum"; fi
      names="$(sed -n 's|^\./||; /./p' <<<"$names")" ;;
    *)
      command -v "$fmt" >/dev/null || fail "sul server manca il programma $fmt"
      newname "$4"; names="$4"
      real="$( { "$fmt" -dc <"$p" 2>/dev/null || true; } | head -c $((FB_MAX_EXTRACT + 1)) | wc -c)" ;;
  esac
  [[ -n "$names" ]] || fail "l'archivio è vuoto"
  [[ $(wc -l <<<"$names") -le $FB_MAX_FILES ]] || fail "l'archivio contiene più di $FB_MAX_FILES elementi"
  if [[ $fmt == tar ]]; then
    if grep -qE '^/|(^|/)\.\.(/|$)' <<<"$names"; then fail "l'archivio contiene percorsi non ammessi (assoluti o con ..)"; fi
  elif grep -qE '^/|\\|(^|/)\.\.?(/|$)' <<<"$names"; then fail "l'archivio contiene percorsi non ammessi (assoluti, con .. o con \\)"; fi
  if grep -qE '(^|/)\.caricamento-' <<<"$names"; then fail "l'archivio contiene nomi riservati (.caricamento-)"; fi
  [[ $real -le $FB_MAX_EXTRACT ]] || fail "il contenuto dell'archivio supera il massimo di $(mb "$FB_MAX_EXTRACT")"
  space_for "$real"
  case "$fmt" in
    zip) unzip -q -n "$p" -d "$t" </dev/null >/dev/null 2>&1 ;;
    tar) "${dec[@]}" <"$p" 2>/dev/null | tar -xf - -C "$t" --no-same-owner --no-same-permissions --delay-directory-restore 2>/dev/null ;;
    *)   "$fmt" -dc <"$p" 2>/dev/null >"$t/$4" ;;
  esac || fail "l'archivio è danneggiato: nessun file estratto"
  # L'archivio può contenere cartelle senza permessi: prima le rendo accessibili
  chmod -R u+rwX "$t"
  fix_perms "$t"
}
# File da aprire nell'editor: imposta real
text_file() {
  have "$1"
  real="$(realpath -e -- "./$1" 2>/dev/null; echo x)"; real="${real%$'\n'x}"
  inside "$real" || fail "il collegamento $1 porta fuori dalla cartella consentita"
  [[ -f "$real" ]] || fail "l'elemento $1 non è un file"
  [[ -r "$real" ]] || fail "il file $1 non è leggibile dall'utente del sito"
  [[ $(stat -c %s -- "$real") -le $FB_MAX_EDIT ]] || fail "il file supera il massimo di $(mb "$FB_MAX_EDIT") per l'apertura: scaricalo"
}
keep_mode() {   # il file sostituito mantiene permessi e, fuori dai siti, proprietario
  [[ $KIND == site ]] || chown --reference="$1" -- "$2"
  chmod --reference="$1" -- "$2"
}

case "$cmd" in
  # ------------------------------------------------------------- lettura ----
  list)   # list <cartella> <massimo> [testo]: record "nome tipo tipo-finale byte ora permessi uid gid destinazione", separati da NUL
    enter "$1"; isnum "$2"
    flt=()
    if [[ -n "${3:-}" ]]; then
      pat="${3//\\/\\\\}"; pat="${pat//\*/\\*}"; pat="${pat//\?/\\?}"; pat="${pat//\[/\\[}"
      flt=(-iname "*$pat*")
    fi
    [[ -r . ]] || fail "cartella non leggibile"
    # head chiude prima della fine se gli elementi sono troppi: non è un errore
    { find . -mindepth 1 -maxdepth 1 -regextype posix-extended ! -regex '\./\.caricamento-[0-9a-f]{32}\.(part|d)' "${flt[@]}" \
        -printf '%f\0%y\0%Y\0%s\0%Ts\0%m\0%U\0%G\0%l\0' 2>/dev/null || true; } | head -z -n $(($2 * 9)) ;;

  dirs)   # sottocartelle, per scegliere la destinazione di uno spostamento
    enter "$1"
    { find . -mindepth 1 -maxdepth 1 -type d ! -name '.caricamento-*' -printf '%f\0' 2>/dev/null || true; } | sort -z -f | head -z -n 2000 ;;

  sizes)  # sizes <cartella> <all|one>: "byte<TAB>nome" chiusi da NUL, per le sottocartelle (all) e per la cartella stessa (".")
    enter "$1"
    # Allo scadere del tempo restano le cartelle già calcolate; un file sparito nel frattempo non è un errore
    if [[ "$2" == all ]]; then timeout 15 du -b0 -d1 . 2>/dev/null || true
    else timeout 50 du -b0 -d0 . 2>/dev/null || true; fi ;;
  count)  # count <cartella> <nomi...>: file, cartelle, byte
    enter "$1"; shift
    for n in "$@"; do have "$n"; done
    set -- "${@/#/./}"
    printf '%s\t%s\t%s\n' "$(count_files "$@")" "$(find "$@" -type d -printf x | wc -c)" \
      "$(du -scb -- "$@" 2>/dev/null | tail -n1 | cut -f1)" ;;

  get)    # prima riga: dimensione; poi il contenuto
    enter "$1"; have "$2"
    real="$(realpath -e -- "./$2" 2>/dev/null; echo x)"; real="${real%$'\n'x}"
    inside "$real" || fail "il collegamento $2 porta fuori dalla cartella consentita"
    [[ -f "$real" ]] || fail "l'elemento $2 non è un file"
    [[ -r "$real" ]] || fail "il file $2 non è leggibile dall'utente del sito"
    exec 3<"$real"
    size="$(stat -L -c %s /dev/fd/3)"
    echo "$size"
    head -c "$size" <&3 ;;

  zip)    # prima riga: "zip"; poi l'archivio, creato mentre viene letto
    enter "$1"; shift
    [[ $# -ge 1 ]] || fail "nessun elemento selezionato"
    for n in "$@"; do have "$n"; done
    set -- "${@/#/./}"
    bad="$(find "$@" \( -type f -o -type d \) ! -readable -printf '%p, ' 2>/dev/null | head -c 300 || true)"
    [[ -z "$bad" ]] || fail "elementi non leggibili: ${bad%, }"
    tot="$(du -scb -- "$@" | tail -n1 | cut -f1)"
    [[ $tot -le $FB_MAX_ZIP ]] || fail "la selezione occupa $(mb "$tot"), il massimo per uno zip è $(mb "$FB_MAX_ZIP")"
    echo zip
    exec zip -q -r -y - -- "$@" ;;

  # ------------------------------------------------------------ modifica ----
  mkdir)
    enter "$1"; newname "$2"
    [[ ! -e "./$2" && ! -L "./$2" ]] || fail "esiste già: $2"
    mkdir -- "./$2" || fail "cartella non creata"
    fix_perms "./$2"
    echo "Cartella creata: $2" ;;

  rename)
    enter "$1"; have "$2"; newname "$3"; no_compose "$2"; no_compose "$3"
    [[ ! -e "./$3" && ! -L "./$3" ]] || fail "esiste già: $3"
    mv -nT -- "./$2" "./$3" || fail "rinomina non riuscita"
    [[ ! -e "./$2" && ! -L "./$2" ]] || fail "rinomina non riuscita: $3 esiste già"
    echo "$2 rinominato in $3" ;;

  mv)     # mv <cartella> <destinazione> <nomi...>
    enter "$2"; dest="$CUR"; enter "$1"; shift 2
    [[ $# -ge 1 ]] || fail "nessun elemento selezionato"
    [[ "$dest" != "$CUR" ]] || fail "gli elementi sono già in questa cartella"
    # Prima tutti i controlli: o si sposta tutto o niente
    for n in "$@"; do
      have "$n"; no_compose "$n"
      if [[ -d "./$n" && ! -L "./$n" ]]; then
        [[ "$dest" != "$CUR/$n" && "$dest" != "$CUR/$n"/* ]] || fail "la cartella $n non si può spostare dentro se stessa"
      fi
      [[ ! -e "$dest/$n" && ! -L "$dest/$n" ]] || fail "nella destinazione esiste già: $n (nulla è stato spostato)"
      if is_compose "$dest/$n"; then fail "compose.yaml si modifica solo dalla pagina dell'app"; fi
    done
    for n in "$@"; do
      mv -nT -- "./$n" "$dest/$n" || fail "spostamento interrotto su: $n"
      [[ ! -e "./$n" && ! -L "./$n" ]] || fail "spostamento interrotto, esiste già: $n"
    done
    echo "Elementi spostati: $#" ;;

  rm)
    enter "$1"; shift
    [[ $# -ge 1 ]] || fail "nessun elemento selezionato"
    for n in "$@"; do have "$n"; no_compose "$n"; done
    rm -rf --one-file-system -- "${@/#/./}" || fail "alcuni elementi non sono stati eliminati"
    echo "Elementi eliminati: $#" ;;

  # --------------------------------------------------------- caricamento ----
  # start -> chunk (più volte) -> finish oppure extract; abort in caso di rinuncia.
  # Il file provvisorio ha permessi 600: Apache non può leggerlo.
  upload-start)   # <cartella> <id> <nome> <byte> <skip|overwrite> <file|zip>
    enter "$1"; upid "$2"; newname "$3"; isnum "$4"
    [[ $4 -le $FB_MAX_UPLOAD ]] || fail "il file supera il massimo di $(mb "$FB_MAX_UPLOAD")"
    if [[ $6 == file ]]; then
      no_compose "$3"
      [[ ! -d "./$3" ]] || fail "esiste già una cartella con questo nome: $3"
      if [[ ( -e "./$3" || -L "./$3" ) && $5 != overwrite ]]; then echo skip; exit 0; fi
    fi
    space_for "$4"
    p=".caricamento-$2.part"
    [[ ! -e "$p" && ! -L "$p" ]] || fail "caricamento già iniziato"
    ( umask 077; set -C; : >"$p" ) || fail "la cartella non è scrivibile"
    chmod 600 "$p"
    echo go ;;

  upload-chunk)   # <cartella> <id> <posizione>; i dati arrivano da stdin
    enter "$1"; upid "$2"; isnum "$3"; p=".caricamento-$2.part"
    [[ -f "$p" && ! -L "$p" ]] || fail "caricamento non trovato: ricomincia"
    [[ $(stat -c %s "$p") -eq $3 ]] || fail "blocco fuori posto: ricomincia il caricamento"
    head -c $((FB_MAX_UPLOAD - $3 + 1)) >>"$p" || fail "scrittura non riuscita (disco pieno?)"
    size="$(stat -c %s "$p")"
    if [[ $size -gt $FB_MAX_UPLOAD ]]; then rm -f "$p"; fail "il file supera il massimo di $(mb "$FB_MAX_UPLOAD")"; fi
    echo "$size" ;;

  upload-abort)
    enter "$1"; upid "$2"
    rm -rf ".caricamento-$2.part" ".caricamento-$2.d" ;;

  upload-finish)  # <cartella> <id> <nome> <byte> <skip|overwrite>
    enter "$1"; upid "$2"; newname "$3"; isnum "$4"; no_compose "$3"; p=".caricamento-$2.part"
    [[ -f "$p" && ! -L "$p" ]] || fail "caricamento non trovato: ricomincia"
    trap 'rm -f "$p"' EXIT
    [[ $(stat -c %s "$p") -eq $4 ]] || fail "file incompleto: ricomincia il caricamento"
    [[ ! -d "./$3" ]] || fail "esiste già una cartella con questo nome: $3"
    if [[ -e "./$3" || -L "./$3" ]]; then
      if [[ $5 != overwrite ]]; then echo skip; exit 0; fi
      fix_perms "./$p"
      if [[ ! -L "./$3" ]]; then keep_mode "./$3" "$p"; fi
    else
      fix_perms "./$p"
    fi
    mv -fT -- "$p" "./$3" || fail "file non salvato: $3"
    echo ok ;;

  extract)        # <cartella> <id> <byte> <skip|overwrite>
    enter "$1"; upid "$2"; isnum "$3"; p=".caricamento-$2.part"; t=".caricamento-$2.d"
    [[ -f "$p" && ! -L "$p" ]] || fail "caricamento non trovato: ricomincia"
    trap 'rm -rf "$p" "$t"' EXIT
    [[ $(stat -c %s "$p") -eq $3 ]] || fail "file incompleto: ricomincia il caricamento"
    mkdir -m 700 "$t"
    open_archive "$p" zip "$t"
    rm -f "$p"
    chmod 700 "$t"
    merge "./$t" "$CUR" "$4"
    printf 'ok\t%s\t%s\t%s\t%s\n' "$N_NEW" "$N_OVER" "$N_SKIP" "$COMPOSE_SKIP" ;;

  # --------------------------------------------- archivi già sul server ----
  unpack)         # <cartella> <archivio> <sottocartella, "" = corrente> <skip|overwrite>
    enter "$1"; have "$2"; here="$CUR"; sub="${3%/}"
    fmt="$(archive_format "$2")" || fail "tipo di archivio non gestito: $2"
    src="$(realpath -e -- "./$2" 2>/dev/null; echo x)"; src="${src%$'\n'x}"
    inside "$src" || fail "il collegamento $2 porta fuori dalla cartella consentita"
    [[ -f "$src" ]] || fail "l'elemento $2 non è un file"
    [[ -r "$src" ]] || fail "il file $2 non è leggibile dall'utente del sito"
    parts=()
    if [[ -n "$sub" ]]; then
      [[ "$sub" != /* && "/$sub/" != *//* ]] || fail "la cartella deve essere una sottocartella di quella corrente"
      IFS=/ read -r -a parts <<<"$sub"
      for n in "${parts[@]}"; do newname "$n"; done
      # Controllata prima di estrarre: dove esiste già deve essere una cartella interna
      for n in "${parts[@]}"; do
        [[ -e "./$n" || -L "./$n" ]] || break
        [[ -d "./$n" ]] || fail "esiste già un file con questo nome: $n"
        real="$(realpath -e -- "./$n"; echo x)"; inside "${real%$'\n'x}" || fail "la cartella $n porta fuori da quella consentita"
        cd -P -- "./$n" || fail "cartella non accessibile: $n"
      done
      cd -P -- "$here"
    fi
    t="$here/.caricamento-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n').d"
    mkdir -m 700 "$t" 2>/dev/null || fail "la cartella non è scrivibile"
    trap 'rm -rf "$t"' EXIT
    name="${2%.*}"
    open_archive "$src" "$fmt" "$t" "$name"
    chmod 700 "$t"
    for n in "${parts[@]}"; do
      if [[ ! -e "./$n" ]]; then mkdir -- "./$n" || fail "cartella non creata: $n"; fix_perms "./$n"; fi
      cd -P -- "./$n" || fail "cartella non accessibile: $n"
    done
    dest="$(pwd -P; echo x)"; dest="${dest%$'\n'x}"
    inside "$dest" || fail "la cartella $sub porta fuori da quella consentita"
    merge "$t" "$dest" "$4"
    printf 'ok\t%s\t%s\t%s\t%s\n' "$N_NEW" "$N_OVER" "$N_SKIP" "$COMPOSE_SKIP" ;;

  # ------------------------------------------------------- file di testo ----
  read)           # <cartella> <nome>: "byte ora sha256 rw|ro", poi il contenuto
    enter "$1"; text_file "$2"
    cp -- "$real" /tmp/testo || fail "il file $2 non è leggibile"
    [[ $(stat -c %s /tmp/testo) -le $FB_MAX_EDIT ]] || fail "il file supera il massimo di $(mb "$FB_MAX_EDIT") per l'apertura: scaricalo"
    if [[ $(tr -d '\000' </tmp/testo | wc -c) -ne $(stat -c %s /tmp/testo) ]]; then fail "il file $2 non è un file di testo"; fi
    mode=ro
    if [[ $KIND != logs && -w "$real" ]] && ! is_compose "$real"; then mode=rw; fi
    printf '%s\t%s\t%s\t%s\n' "$(stat -c %s /tmp/testo)" "$(stat -c %Y "$real")" "$(sha256sum </tmp/testo | cut -d' ' -f1)" "$mode"
    cat /tmp/testo ;;

  write)          # <cartella> <nome> <sha256 del contenuto aperto, "force" = comunque> <byte>; dati da stdin
    enter "$1"; isnum "$4"
    [[ $4 -le $FB_MAX_EDIT ]] || fail "il file supera il massimo di $(mb "$FB_MAX_EDIT") per la modifica"
    cat >/tmp/nuovo
    [[ $(stat -c %s /tmp/nuovo) -eq $4 ]] || fail "contenuto incompleto: file non salvato"
    text_file "$2"
    if is_compose "$real"; then fail "compose.yaml si modifica solo dalla pagina dell'app"; fi
    [[ -w "$real" ]] || fail "il file $2 non è modificabile dall'utente del sito"
    cp -- "$real" /tmp/prima || fail "il file $2 non è leggibile"
    if [[ "$3" != force && "$(sha256sum </tmp/prima | cut -d' ' -f1)" != "$3" ]]; then echo conflict; exit 0; fi
    space_for "$4"
    # Si riscrive il contenuto, senza sostituire il file: restano proprietario, permessi, ACL e i
    # collegamenti (un container che monta il singolo file altrimenti vedrebbe ancora il vecchio)
    if ! cat /tmp/nuovo >"$real"; then
      cat /tmp/prima >"$real" || true
      fail "scrittura non riuscita: file non salvato"
    fi
    printf 'ok\t%s\n' "$(sha256sum </tmp/nuovo | cut -d' ' -f1)" ;;

  cleanup)        # resti di caricamenti interrotti da più di un giorno
    find . -xdev -regextype posix-extended -regex '.*/\.caricamento-[0-9a-f]{32}\.(part|d)' -mmin +1440 -prune -exec rm -rf {} + ;;

  *) fail "comando non ammesso: $cmd" ;;
esac
