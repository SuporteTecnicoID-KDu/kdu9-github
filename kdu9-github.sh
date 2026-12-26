#!/usr/bin/env bash
# ==========================================================================
# Projeto          : Linux KDu9 (Index Data)
# Script           : kdu9-github — painel gráfico do GitHub
# --------------------------------------------------------------------------
# Serve para o DONO do projeto organizar o GitHub sem decorar comandos:
#   • lista os repositórios da conta;
#   • cria pasta dentro de um repositório (com .gitkeep);
#   • envia um ou vários arquivos para uma pasta;
#   • cria repositório novo;
#   • mostra o que já existe numa pasta;
#   • NÃO grava o token no disco por padrão: ele fica só na memória, porque
#     esta máquina é a MASTER e os clones não podem herdar o token. Quem quiser
#     guardar precisa marcar a caixa "Guardar neste computador" (fica em
#     ~/.config/kdu9/github.token, permissão 600).
#     Alternativa sem arquivo: exportar KDU9_GITHUB_TOKEN antes de abrir.
#
# Requisitos: bash, yad, curl, jq (todos presentes no KDu9).
# Uso: kdu9-github.sh   (ou duplo clique no ícone)
#
# Token: crie em https://github.com/settings/tokens
#        marque o escopo "repo" (clássico) ou Contents: Read and write (fine-grained).
# --------------------------------------------------------------------------
# Otimizações de 06/12/2026 (versão anterior guardada em
# kdu9-github.sh.orig-20261206):
#   1) ARQUIVOS GRANDES: o corpo do commit agora é montado com "jq -Rs"
#      lendo do stdin. Antes o base64 ia como argumento de linha de comando e
#      o Linux recusava acima de 96 KB ("Lista de argumentos muito longa").
#      Agora vai até o limite da API do GitHub (100 MB por arquivo).
#   2) SEM JANELA DE ERRO EM ARQUIVO NOVO: a consulta do "sha" tratava o 404
#      (arquivo que ainda não existe) como falha e abria um erro por arquivo.
#   3) TOKEN FORA DA LINHA DE COMANDO: o cabeçalho de autorização vai por
#      "curl -K -" (stdin), então não aparece em "ps" para outros usuários.
#   4) Barra de progresso no envio de vários arquivos.
#   5) Aviso claro quando um arquivo passa de 100 MB (aí precisa de git LFS).
#   6) Nova tentativa em falha de rede, e envio recomeça se o sha mudou (409).
#   7) Lista de arquivos do yad normalizada (espaço e separador "\n" literal).
#   8) SEGURANÇA PARA CLONES: gravar o token no disco agora é DESLIGADO por
#      padrão. Esta pasta (/opt/Scripts) é a que vira clone de distribuição,
#      então nada de token, histórico ou dado do dono pode sair daqui.
#      Numa máquina só sua, para habilitar o "Guardar neste computador":
#          export KDU9_GITHUB_ALLOW_SAVE=1
#      O arquivo, se existir de antes, é APAGADO ao abrir o painel sem essa
#      variável. O token segue valendo na sessão (memória) ou por
#      KDU9_GITHUB_TOKEN.
# ==========================================================================
set -u

APP="KDu9 • GitHub"
CONF_DIR="$HOME/.config/kdu9"
TOKEN_FILE="$CONF_DIR/github.token"
API="https://api.github.com"
LIMITE_API=$((100 * 1024 * 1024))   # limite de 100 MB por arquivo na API
TEMA_DIR="/opt/Scripts/Progs/KDu9-Sw-Center/KDu9-GRUB-Rescue"
[ -d "$TEMA_DIR/themes/KDu9Royal" ] && export XDG_DATA_DIRS="$TEMA_DIR:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
export GTK_THEME="${KDU9_REL_TEMA:-KDu9Royal}"

command -v yad >/dev/null 2>&1 || { echo "yad não encontrado." >&2; exit 1; }
command -v jq  >/dev/null 2>&1 || { echo "jq não encontrado (sudo apt install jq)." >&2; exit 1; }

ok()    { yad --info --title="$APP" --text="$1" --width=420 --center >/dev/null 2>&1; }
erro()  { yad --error --title="$APP" --text="$1" --width=520 --center >/dev/null 2>&1; }
pergunta() { yad --question --title="$APP" --text="$1" --width=460 --center >/dev/null 2>&1; }

# ---------------------------------------------------------------- token -----
# Gravar token em disco só é permitido se KDU9_GITHUB_ALLOW_SAVE=1.
# Motivo: /opt/Scripts vai inteiro para os clones distribuídos; nada pessoal
# (token, histórico) pode nascer numa máquina que gera clone.
guardar_permitido() { [ "${KDU9_GITHUB_ALLOW_SAVE:-0}" = "1" ]; }

token_pedir() {
    local dados t guardar="" campos=() aviso rc
    local url_token="https://github.com/settings/tokens"
    while :; do
        campos=(--field="Token:H")
        guardar=""
        if guardar_permitido; then
            campos+=(--field="Guardar neste computador (não use em máquina que vira clone):CHK")
            aviso="Se guardar no disco, ele vai junto com clones desta máquina."
        else
            aviso="Nesta máquina o token <b>não é gravado em disco</b> (vale só até fechar o painel)."
        fi
        dados=$(yad --form --title="$APP — token" --center --width=620 \
            --text="Cole o token do GitHub.\n\nCrie em: $url_token\nEscopo necessário: <b>repo</b> (clássico) ou Contents: Read and write (fine-grained).\n\nO token fica <b>somente na memória</b> e vale até fechar o painel.\n$aviso" \
            "${campos[@]}" \
            --button="Abrir página do token:2" --button="Cancelar:1" --button="OK:0" \
            --separator='\t' 2>/dev/null)
        rc=$?
        case "$rc" in
            2) xdg-open "$url_token" >/dev/null 2>&1 & continue ;;
            0) ;;
            *) return 1 ;;
        esac
        t="${dados%%$'\t'*}"
        if guardar_permitido; then
            IFS=$'\t' read -r _ guardar <<< "$dados"
        fi
        t="$(printf '%s' "$t" | tr -d '[:space:]')"
        [ -n "$t" ] || return 1
        TOKEN="$t"
        if [ "$guardar" = "TRUE" ] && guardar_permitido; then
            mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR" 2>/dev/null || true
            ( umask 077; printf '%s' "$TOKEN" > "$TOKEN_FILE" )
            chmod 600 "$TOKEN_FILE"
        else
            rm -f "$TOKEN_FILE"
        fi
        token_validar && return 0
        # token inválido: token_validar já mostrou erro; volta para tentar de novo
    done
}

token_carregar() {
    TOKEN="${KDU9_GITHUB_TOKEN:-}"
    if [ -z "$TOKEN" ] && [ -s "$TOKEN_FILE" ]; then
        TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"
    fi
    [ -n "$TOKEN" ] || return 1
    token_validar
}

token_validar() {
    local r
    r=$(api GET /user) || return 1
    USUARIO="$(printf '%s' "$r" | jq -r '.login // empty')"
    [ -n "$USUARIO" ]
}

# ---------------------------------------------------------------- API -------
# curl_api [args do curl...]
#   O token vai por arquivo de configuração no stdin (-K -), nunca como
#   argumento, para não aparecer na lista de processos ("ps aux").
curl_api() {
    printf 'header = "Authorization: Bearer %s"\n' "${TOKEN:-}" |
        curl -K - -sS --retry 3 --retry-delay 2 --retry-connrefused \
             -H "Accept: application/vnd.github+json" \
             -H "User-Agent: KDu9-GitHub" "$@"
}

# api METODO CAMINHO [json]  → imprime o corpo; retorna !=0 em erro HTTP.
#   Erros aparecem em janela. Para consulta que pode dar 404 (arquivo novo),
#   use sha_remoto, que é silencioso.
api() {
    local metodo="$1" caminho="$2" corpo="${3:-}" saida codigo tmp="" msg
    local args=(-X "$metodo" -w $'\n%{http_code}')
    if [ -n "$corpo" ]; then
        tmp="$(mktemp)" || return 1
        printf '%s' "$corpo" > "$tmp"
        args+=(-H "Content-Type: application/json" --data-binary "@$tmp")
    fi
    if ! saida=$(curl_api "${args[@]}" "$API$caminho" 2>/dev/null); then
        [ -n "$tmp" ] && rm -f "$tmp"
        erro "Sem conexão com o GitHub.\nVerifique a internet e tente de novo."
        return 1
    fi
    [ -n "$tmp" ] && rm -f "$tmp"
    codigo="${saida##*$'\n'}"
    saida="${saida%$'\n'*}"
    if [ "${codigo:0:1}" != "2" ]; then
        msg=$(printf '%s' "$saida" | jq -r '.message? // empty' 2>/dev/null)
        [ -n "$msg" ] || msg="$saida"
        erro "O GitHub respondeu $codigo.\n\n$msg"
        return 1
    fi
    printf '%s' "$saida"
}

# Codifica cada pedaço do caminho (espaço, acento) mantendo as barras.
# Correção 26/12/2026: arquivo com espaço/acento no nome falhava no envio
# porque o caminho ia cru na URL da API.
urlencode_path() {
    printf '%s' "$1" | jq -sRr 'split("/") | map(@uri) | join("/")'
}

# sha_remoto REPO DESTINO → imprime o sha do arquivo (vazio se não existe).
#   404 aqui é normal (arquivo novo) e NÃO abre janela de erro.
sha_remoto() {
    local repo="$1" destino="$2" saida codigo
    saida=$(curl_api -X GET -w $'\n%{http_code}' "$API/repos/$repo/contents/$(urlencode_path "$destino")" 2>/dev/null) || return 0
    [ -n "$saida" ] || return 0
    codigo="${saida##*$'\n'}"
    case "$codigo" in
        200) printf '%s' "${saida%$'\n'*}" | jq -r '.sha // empty' 2>/dev/null ;;
        404|409) : ;;   # não existe (ou pasta): é arquivo novo
        *) erro "Não consegui consultar <b>$destino</b> (HTTP $codigo)." ;;
    esac
    return 0
}

# enviar_um REPO DESTINO ARQUIVO [SHA] → 0 = enviado
#   Monta o JSON do commit com "jq -Rs" lendo do stdin (sem limite de 96 KB)
#   e manda por --data-binary de um arquivo temporário.
enviar_um() {
    local repo="$1" destino="$2" arq="$3" sha="${4:-}" tmp saida codigo
    tmp="$(mktemp)" || return 1
    if ! base64 -w0 < "$arq" |
        jq -Rs --arg m "KDu9: envia $(basename "$arq")" --arg s "$sha" \
            '{message:$m, content:.} + (if $s != "" then {sha:$s} else {} end)' > "$tmp"; then
        rm -f "$tmp"; return 1
    fi
    saida=$(curl_api -X PUT -H "Content-Type: application/json" \
                --data-binary "@$tmp" -w $'\n%{http_code}' \
                "$API/repos/$repo/contents/$(urlencode_path "$destino")" 2>/dev/null)
    rm -f "$tmp"
    [ -n "$saida" ] || return 1
    codigo="${saida##*$'\n'}"
    case "$codigo" in
        2*) return 0 ;;
        409) return 2 ;;   # o arquivo mudou no meio: quem chamou decide repetir
        *)  MENSAGEM_ERRO=$(printf '%s' "${saida%$'\n'*}" | jq -r '.message? // empty' 2>/dev/null)
            return 1 ;;
    esac
}

# ---------------------------------------------------------------- escolhas --
escolher_repo() {
    local json out
    local -a rows=()
    json=$(api GET "/user/repos?per_page=100&sort=updated") || return 1
    mapfile -t rows < <(printf '%s' "$json" | jq -r '.[] | "FALSE", .full_name, (if .private then "privado" else "público" end), (.updated_at[0:10])')
    [ "${#rows[@]}" -gt 0 ] || { erro "Esta conta não tem repositórios."; return 1; }
    out=$(yad --list --radiolist \
        --title="$APP — escolha o repositório" \
        --center --width=760 --height=460 \
        --text="Passo 1 de 3: marque UM repositório (bolinha) e clique em <b>Selecionar</b>." \
        --column="Sel:RD" --column="Repositório" --column="Tipo" --column="Atualizado" \
        --print-column=2 --separator=$'\t' --no-escape \
        --button="Cancelar:1" --button="Selecionar:0" \
        "${rows[@]}" 2>/dev/null) || return 1
    out="${out%%$'\t'*}"
    out="${out//$'\n'/}"
    [ -n "$out" ] || { erro "Nenhum repositório marcado. Marque um e clique em <b>Selecionar</b>."; return 1; }
    printf '%s' "$out"
}

escolher_pasta() { # dono/repo → pasta (vazia = raiz)
    local repo="$1" p
    p=$(yad --entry --title="$APP — pasta de destino" --center --width=560 \
        --text="Passo 2 de 3 — Repositório: <b>$repo</b>\n\nDigite a pasta de destino DENTRO do repositório.\nDeixe vazio para colocar na raiz.\nExemplo: KDu9-Agendar" \
        --button="Cancelar:1" --button="Continuar:0" \
        --separator='' 2>/dev/null) || return 1
    printf '%s' "$(printf '%s' "$p" | sed 's|^/*||; s|/*$||')"
}

# O yad pode devolver a lista com quebras de linha reais ou com o texto "\n".
normalizar_lista() {
    case "$1" in
        *$'\n'*) printf '%s' "$1" ;;
        *)       printf '%s' "$1" | sed 's/\\n/\n/g' ;;
    esac
}

# escolher_arquivos → seletor de arquivos do sistema (vários de uma vez);
# devolve os caminhos marcados, um por linha.
# Correção 26/12/2026: antes a lista vinha fixa de
# /tmp/opencode/PROJETOS-GITHUB/KDu9-Agendar e, se a pasta não existisse,
# a função voltava em silêncio — parecia que o botão não fazia nada.
# Nano-bug 26/12/2026: no tema KDu9Royal a tarja de seleção do seletor
# fica invisível (marca, mas não se vê). Só o seletor abre em Adwaita.
escolher_arquivos() {
    local out rc
    out=$(GTK_THEME=Adwaita yad --file-selection --multiple \
        --title="$APP — escolha os arquivos (Passo 3 de 3)" \
        --center --width=900 --height=560 \
        --separator=$'\n' \
        --button="Cancelar:1" --button="Selecionar:0" \
        2>/dev/null)
    rc=$?
    [ "$rc" -eq 0 ] || return 1
    [ -n "$out" ] || { erro "Nenhum arquivo escolhido."; return 1; }
    printf '%s' "$out"
}

# ---------------------------------------------------------------- ações -----
acao_criar_pasta() {
    local repo pasta corpo
    repo=$(escolher_repo) || return 0
    [ -n "$repo" ] || return 0
    pasta=$(escolher_pasta "$repo") || return 0
    [ -n "$pasta" ] || { erro "Digite o nome da pasta."; return 0; }
    corpo=$(jq -n --arg m "KDu9: cria pasta $pasta" --arg c "$(printf '%s' 'Pasta criada pelo painel KDu9.' | base64 -w0)" \
        '{message:$m, content:$c}')
    api PUT "/repos/$repo/contents/$pasta/.gitkeep" "$corpo" >/dev/null || return 0
    ok "Pasta criada:\n\n$repo/$pasta"
}

acao_enviar_arquivos() {
    local repo pasta arquivos lista f nome destino sha
    local -a fila=() aceitos=() shas=()
    local ignorados=0 grandes=0 total=0 falhas=0 enviados=0 i pct
    local total_bytes=0 rc

    repo=$(escolher_repo) || return 0
    [ -n "$repo" ] || return 0
    pasta=$(escolher_pasta "$repo") || return 0
    arquivos=$(escolher_arquivos) || return 0
    [ -n "$arquivos" ] || return 0
    lista=$(normalizar_lista "$arquivos")

    # 1) monta a fila: ignora o que não é arquivo e barra o que passa de 100 MB
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ -f "$f" ] || { ignorados=$((ignorados+1)); continue; }
        if [ "$(stat -c %s "$f")" -gt "$LIMITE_API" ]; then
            grandes=$((grandes+1)); continue
        fi
        fila+=("$f")
    done <<< "$lista"

    if [ "$grandes" -gt 0 ]; then
        erro "$grandes arquivo(s) passam do limite de 100 MB da API do GitHub\ne não foram incluídos.\n\nPara esses, use <b>git push</b> ou Git LFS."
    fi
    [ "${#fila[@]}" -gt 0 ] || { ok "Nenhum arquivo válido para enviar.\n\nIgnorados: $ignorados"; return 0; }

    # 2) confere o que já existe e pergunta uma vez por arquivo (sem progresso)
    for f in "${fila[@]}"; do
        nome="$(basename "$f")"
        destino="${pasta:+$pasta/}$nome"
        sha=$(sha_remoto "$repo" "$destino")
        if [ -n "$sha" ]; then
            pergunta "Já existe <b>$destino</b>.\n\nSubstituir pela versão escolhida?" || continue
        fi
        aceitos+=("$f")
        shas+=("$sha")
        total_bytes=$((total_bytes + $(stat -c %s "$f")))
    done

    local n_aceitos=${#aceitos[@]}
    [ "$n_aceitos" -gt 0 ] || { ok "Nada enviado."; return 0; }
    pergunta "Enviar <b>$n_aceitos</b> arquivo(s) ($(( total_bytes / 1024 )) KB) para\n\n<b>$repo/${pasta:-/}</b>?" || return 0

    # 3) envia com barra de progresso
    exec {PROG_FD}> >(yad --progress --title="$APP — enviando" --center --width=560 \
        --auto-close --no-cancel --text="Enviando…" --percentage=0 2>/dev/null) 2>/dev/null || PROG_FD=""
    total=$n_aceitos
    for ((i = 0; i < n_aceitos; i++)); do
        f="${aceitos[$i]}"; sha="${shas[$i]}"
        nome="$(basename "$f")"
        destino="${pasta:+$pasta/}$nome"
        pct=$(( (i + 1) * 100 / total ))
        [ -n "${PROG_FD:-}" ] && printf '%d\n#%s\n' "$(( i * 100 / total ))" "$nome" >&"$PROG_FD" 2>/dev/null

        enviar_um "$repo" "$destino" "$f" "$sha"; rc=$?
        if [ "$rc" = "2" ]; then
            # o sha mudou entre a consulta e o envio: repete com o novo
            sha=$(sha_remoto "$repo" "$destino")
            enviar_um "$repo" "$destino" "$f" "$sha"; rc=$?
        fi
        if [ "$rc" = "0" ]; then
            enviados=$((enviados+1))
        else
            falhas=$((falhas+1))
            FALHAS_TXT="${FALHAS_TXT:-}  • $destino — ${MENSAGEM_ERRO:-falha}\n"
        fi
    done
    [ -n "${PROG_FD:-}" ] && exec {PROG_FD}>&- 2>/dev/null

    if [ "$falhas" -eq 0 ]; then
        ok "Envio concluído.\n\nArquivos: $enviados\nFalhas: 0\n\nDestino: $repo/${pasta:-/}"
    else
        erro "Envio terminado com falha.\n\nEnviados: $enviados\nFalhas: $falhas\n\n${FALHAS_TXT:-}"
    fi
}

acao_criar_repo() {
    local dados nome desc priv corpo
    dados=$(yad --form --title="$APP — novo repositório" --center --width=620 \
        --text="Cria um repositório na conta <b>$USUARIO</b>." \
        --field="Nome" --field="Descrição" --field="Privado?:CHK" \
        --separator='\t' 2>/dev/null) || return 0
    IFS=$'\t' read -r nome desc priv <<< "$dados"
    nome="$(printf '%s' "$nome" | tr -d '[:space:]')"
    [ -n "$nome" ] || { erro "Digite o nome do repositório."; return 0; }
    [ "$priv" = "TRUE" ] && priv=true || priv=false
    corpo=$(jq -n --arg n "$nome" --arg d "$desc" --argjson p "$priv" \
        '{name:$n, description:$d, private:$p, auto_init:true}')
    api POST /user/repos "$corpo" >/dev/null || return 0
    ok "Repositório criado:\n\n$USUARIO/$nome"
}

acao_ver_conteudo() {
    local repo pasta json
    local -a rows=()
    repo=$(escolher_repo) || return 0
    [ -n "$repo" ] || return 0
    pasta=$(escolher_pasta "$repo") || return 0
    json=$(api GET "/repos/$repo/contents/${pasta}") || return 0
    if printf '%s' "$json" | jq -e 'type=="array"' >/dev/null 2>&1; then
        mapfile -t rows < <(printf '%s' "$json" | jq -r '.[] | .name, (if .type=="dir" then "pasta" else "arquivo" end), (if .type=="dir" then "-" else ((.size/1024*10|round)/10|tostring)+" KB" end)')
        yad --list --title="$APP — $repo/${pasta:-/}" --center --width=760 --height=460 \
            --text="Conteúdo de <b>$repo/${pasta:-/}</b>" \
            --column="Nome" --column="Tipo" --column="Tamanho" --no-headers \
            --button="Fechar:0" \
            "${rows[@]}" 2>/dev/null || return 0
    else
        ok "É um arquivo:\n\n$repo/${pasta}\n\n$(printf '%s' "$json" | jq -r '.size|tostring') bytes"
    fi
}

# ---------------------------------------------------------------- menu ------
menu() {
    local rc
    while :; do
        yad --title="$APP — $USUARIO" --center --width=720 --height=260 \
            --text="<b>O que você quer fazer?</b>\n\nClique no botão da ação.\nPara publicar o KDu9-Agendar, use <b>Enviar arquivos</b>." \
            --button="Sair:1" \
            --button="Trocar token:2" \
            --button="Ver conteúdo:6" \
            --button="Criar pasta:4" \
            --button="Criar repositório:3" \
            --button="Enviar arquivos:0" 2>/dev/null
        rc=$?
        case "$rc" in
            0) acao_enviar_arquivos ;;
            3) acao_criar_repo ;;
            4) acao_criar_pasta ;;
            6) acao_ver_conteudo ;;
            2) token_pedir || true ;;
            1|252) exit 0 ;;
            *) exit 0 ;;
        esac
    done
}

# Só abre a interface quando executado; permite testar as funções com `source`.
TOKEN=""; USUARIO=""
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    # Máquina que não liberou o "guardar": nenhum token fica no disco.
    guardar_permitido || rm -f "$TOKEN_FILE"
    token_carregar || token_pedir || exit 0
    menu
fi
