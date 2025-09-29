#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
#
# 厦门报纸电子版下载器 (Xiamen e-Newspaper Downloader)
#
# 经过优化的版本，旨在提高代码的结构化、可维护性和用户体验。
#
# ==============================================================================

# --- 全局配置 ---
: "${MAX_CONCURRENCY:=4}"      # 最大并发下载数
: "${CONNECT_TIMEOUT:=20}"     # 连接超时时间 (秒)
: "${MAX_TIME:=300}"           # 单个文件最大下载时间 (秒)
: "${DOWNLOAD_ROOT:=downloads}" # 下载文件根目录

# 用户代理
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

# --- 颜色和日志函数 ---
# 在非交互式终端中禁用颜色
if [[ -t 1 ]]; then
    C_GREEN="$(tput setaf 2)"; C_YELLOW="$(tput setaf 3)"; C_RED="$(tput setaf 1)"; C_BLUE="$(tput setaf 4)"; C_CYAN="$(tput setaf 6)"; C_MAGENTA="$(tput setaf 5)"; C_RESET="$(tput sgr0)"
else
    C_GREEN=""; C_YELLOW=""; C_RED=""; C_BLUE=""; C_CYAN=""; C_MAGENTA=""; C_RESET=""
fi

# ===== 日志函数 =====
log()   { printf '%b[信息]%b %s\n'  "${C_BLUE}"    "${C_RESET}" "$*"; }
ok()    { printf '%b[成功]%b %s\n'  "${C_GREEN}"   "${C_RESET}" "$*"; }
warn()  { printf '%b[警告]%b %s\n'  "${C_YELLOW}"  "${C_RESET}" "$*"; }
err()   { printf '%b[错误]%b %s\n'  "${C_RED}"     "${C_RESET}" "$*" >&2; }
title() { printf '%b[标题]%b %s\n'  "${C_MAGENTA}" "${C_RESET}" "$*"; }
menu()  { printf '%b[菜单]%b %s\n'  "${C_CYAN}"    "${C_RESET}" "$*"; }

# ===== 交互式功能 =====
show_welcome() {
    echo
    title "======================================"
    title "        厦门报纸电子版下载器"
    title "        支持厦门日报和厦门晚报"
    title "======================================"
    echo
}

get_paper_choice() {
    local choice
    while true; do
        menu "请选择要下载的报纸："
        echo
        menu "  1. 厦门日报"
        menu "  2. 厦门晚报"
        echo
        printf '%b请输入选项 (1-2): %b' "${C_CYAN}" "${C_RESET}"
        read -r choice

        case "${choice}" in
            1)
                PAPER_CODE="xmrb"
                PAPER_NAME="厦门日报"
                PAPER_DIR="xiamen_daily"
                ok "已选择：${PAPER_NAME}"
                break
                ;;
            2)
                PAPER_CODE="xmwb"
                PAPER_NAME="厦门晚报" 
                PAPER_DIR="xiamen_evening"
                ok "已选择：${PAPER_NAME}"
                break
                ;;
            *)
                err "无效选择，请输入 1 或 2"
                echo
                ;;
        esac
    done
}

get_download_date() {
    local date_input
    local default_date
    default_date=$(date +%Y%m%d)

    echo
    menu "请输入要下载的日期："
    menu "  - 整月下载：YYYYMM (如: 202505)"
    menu "  - 单日下载：YYYYMMDD (如: ${default_date})"
    menu "  - 当天下载：直接按回车"
    echo
    printf '%b请输入日期: %b' "${C_CYAN}" "${C_RESET}"

    read -r date_input
    DOWNLOAD_MODE="daily" # 默认是每日

    # 如果输入为空，使用默认日期
    if [[ -z "${date_input}" ]]; then
        date_input="${default_date}"
    fi

    # 验证日期格式
    if [[ "${date_input}" =~ ^[0-9]{8}$ ]]; then
        # 进一步验证日期有效性 (兼容macOS和Linux)
        if date -j -f "%Y%m%d" "${date_input}" >/dev/null 2>&1 || date -d "${date_input}" >/dev/null 2>&1; then
            DATE_INPUT="${date_input}"
            DOWNLOAD_MODE="daily"
            ok "已设置为单日下载：${DATE_INPUT}"
        else
            err "日期格式错误或日期无效"
            exit 1
        fi
    elif [[ "${date_input}" =~ ^[0-9]{6}$ ]]; then
        if date -j -f "%Y%m" "${date_input}01" >/dev/null 2>&1 || date -d "${date_input}01" >/dev/null 2>&1; then
            DATE_INPUT="${date_input}"
            DOWNLOAD_MODE="monthly"
            ok "已设置为整月下载：${DATE_INPUT}"
        else
            err "月份格式错误或月份无效"
            exit 1
        fi
    else
        err "输入格式错误，请使用 YYYYMMDD 或 YYYYMM 格式"
        exit 1
    fi
}

show_download_info() {
    echo
    title "======================================"
    title "           下载信息摘要"
    title "======================================"
    log "报纸类型：${PAPER_NAME}"
    if [[ "${DOWNLOAD_MODE}" == "daily" ]]; then
        local YEAR="${DATE_INPUT:0:4}"
        local MONTH="${DATE_INPUT:4:2}"
        local DAY="${DATE_INPUT:6:2}"
        log "下载日期：${YEAR}年${MONTH}月${DAY}日"
        log "下载目录：./${PAPER_DIR}/${YEAR}/${MONTH}/${DAY}/"
    else
        local YEAR="${DATE_INPUT:0:4}"
        local MONTH="${DATE_INPUT:4:2}"
        log "下载月份：${YEAR}年${MONTH}月"
        log "下载目录：./${PAPER_DIR}/${YEAR}/${MONTH}/"
    fi
    log "并发数量：${MAX_CONCURRENCY}"
    title "======================================"
    echo
}

confirm_download() {
    local confirm
    printf '%b确认开始下载？[Y/n]: %b' "${C_YELLOW}" "${C_RESET}"
    read -r confirm

    case "${confirm}" in
        ""|"y"|"Y"|"yes"|"YES"|"是"|"确认")
            return 0
            ;;
        *)
            warn "用户取消下载"
            exit 0
            ;;
    esac
}

# ==============================================================================
#
# 核心下载逻辑
#
# ==============================================================================

# --- 路径解析与文件名处理 ---

# 入口页所在目录（仅用于补全相对路径）
resolve_base_url() {
    local src="$1"
    if [[ -f "$src" ]]; then
        echo ""
    else
        echo "$src" | sed -E 's#(^https?://[^/]+/.*)/[^/]+$#\1/#'
    fi
}

# 将PDF路径转换为绝对URL
to_abs_pdf_url() {
    local href="$1"
    local base_url="$2"
    local abs=""
    if [[ "${href}" =~ ^https?:// ]]; then
        abs="${href}"
    elif [[ "${href}" == ../../../../pdf/* ]]; then
        local tail="${href#../../../../}"
        abs="https://epaper.xmrb.com/${PAPER_CODE}/${tail}"
    else
        if [[ -n "${base_url}" ]]; then
            case "${href}" in
                ./*)  abs="${base_url}${href#./}";;
                ../*) abs="$(echo "${base_url%/}" | sed 's#[^/]+/$##')${href#../}";;
                *)    abs="${base_url}${href}";;
            esac
        else
            abs="${href}"
        fi
    fi
    printf '%s' "${abs}"
}

# 清理文件名中的非法字符
sanitize_filename() {
    printf '%s' "$1" | sed 's#[/\\<>|*?"'"'"'[:cntrl:]]#_#g' | sed 's/^[[:space:].]\+//; s/[[:space:].]\+$//'
}

# --- 单文件下载函数 ---
download_one() {
    local li="$1"
    local date="$2"
    local download_dir="$3"
    local base_url="$4"

    local title_raw title pdf_href pdf_url safe_name
    title_raw="$(printf '%s' "${li}" | sed -E 's#.*<a[^>]*>##; s#</a>.*##')"
    title="$(printf '%s' "${title_raw}" | sed 's/<[^>]*>//g; s/^[[:space:]]+//; s/[[:space:]]+$//')"
    [[ -n "${title}" ]] || return 0

    pdf_href="$(printf '%s' "${li}" | grep -Eo '<input[^>]*type="hidden"[^>]*value="[^"]+\.pdf"' | sed -E 's#.*value="([^"]+\.pdf)".*#\1#')"
    [[ -n "${pdf_href}" ]] || return 0

    pdf_url="$(to_abs_pdf_url "${pdf_href}" "${base_url}")"
    [[ -n "${pdf_url}" ]] || return 0

    safe_name="$(sanitize_filename "${date}-${title}")"

    if [[ -f "${download_dir}/${safe_name}.pdf" ]]; then
        warn "文件已存在，跳过：${safe_name}.pdf"
        return 0
    fi

    log "下载：${title}"
    if curl -sSL --connect-timeout "${CONNECT_TIMEOUT}" --max-time "${MAX_TIME}" -A "${UA}" -o "${download_dir}/${safe_name}.pdf" "${pdf_url}"; then
        if file "${download_dir}/${safe_name}.pdf" | grep -q "PDF"; then
            ok "完成：${safe_name}.pdf"
        else
            warn "非 PDF，删除：${safe_name}.pdf"
            rm -f "${download_dir}/${safe_name}.pdf" || true
        fi
    else
        err "下载失败：${title}"
        rm -f "${download_dir}/${safe_name}.pdf" || true
    fi
}

# --- 单日下载主函数 ---
process_single_day() {
    local date_to_process="$1"
    local YEAR="${date_to_process:0:4}"
    local MONTH="${date_to_process:4:2}"
    local DAY="${date_to_process:6:2}"

    echo
    title "=================================================="
    title "  处理日期: ${YEAR}-${MONTH}-${DAY}"
    title "=================================================="

    local PAGE_SRC="https://epaper.xmrb.com/${PAPER_CODE}/pc/col/${YEAR}${MONTH}/${DAY}/node_A01.html"
    local DOWNLOAD_DIR="./${PAPER_DIR}/${YEAR}/${MONTH}/${DAY}"
    mkdir -p "${DOWNLOAD_DIR}"

    local TMP_DIR
    TMP_DIR="$(mktemp -d -t xmrb.XXXXXX)"
    trap 'rm -rf "${TMP_DIR}" 2>/dev/null; trap - RETURN' RETURN

    local BASE_URL
    BASE_URL="$(resolve_base_url "${PAGE_SRC}")"

    local HTML_PAGE="${TMP_DIR}/page.html"
    log "获取页面：${PAGE_SRC}"
    if ! curl -sSL --connect-timeout "${CONNECT_TIMEOUT}" --max-time "${MAX_TIME}" -A "${UA}" -o "${HTML_PAGE}" "${PAGE_SRC}"; then
        err "页面下载失败: ${PAGE_SRC}"
        return 1
    fi
    [[ -s "${HTML_PAGE}" ]] || { err "页面为空: ${PAGE_SRC}"; return 1; }

    local LAYOUT_HTML="${TMP_DIR}/layout.html"
    awk 'BEGIN{flag=0}
/<ul[^>]*id="layoutlist"[^>]*>/ {flag=1}
flag==1 {print}
/<\/ul>/ && flag==1 {exit}' "${HTML_PAGE}" > "${LAYOUT_HTML}"

    [[ -s "${LAYOUT_HTML}" ]] || { err "未找到版面目录 #layoutlist"; return 1; }

    local LIS_FILE="${TMP_DIR}/layout.lis"
    printf '%s' "$(tr '\n' ' ' < "${LAYOUT_HTML}")" \
    | awk -v RS='</[Ll][Ii]>' '/<[Ll][Ii]/{print $0 "</li>"}' \
    > "${LIS_FILE}"
    [[ -s "${LIS_FILE}" ]] || { err "未解析出任何 li 块"; return 1; }

    log "开始下载 ${PAPER_NAME} 日期 ${date_to_process}（并发 ${MAX_CONCURRENCY}）…"

    local pids=()
    while IFS= read -r li; do
        download_one "${li}" "${date_to_process}" "${DOWNLOAD_DIR}" "${BASE_URL}" &
        pids+=( "$!" )

        if (( ${#pids[@]} >= MAX_CONCURRENCY )); then
            wait "${pids[0]}" || true
            pids=( "${pids[@]:1}" )
        fi
    done < "${LIS_FILE}"

    for pid in "${pids[@]}"; do
        wait "${pid}" || true
    done

    echo
    local count
    count="$(ls -1 "${DOWNLOAD_DIR}"/*.pdf 2>/dev/null | wc -l | tr -d ' ')"
    if [[ "${count}" -gt 0 ]]; then
        ok "日期 ${date_to_process} 下载完成，共 ${count} 个 PDF。目录：${DOWNLOAD_DIR}"
    else
        warn "日期 ${date_to_process} 未下载到 PDF。"
    fi
}

# --- 主程序 ---
main() {
    if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
        echo
        title "厦门报纸电子版下载器使用说明"
        echo
        menu "交互模式："
        menu "  ${0}"
        echo
        menu "命令行模式："
        menu "  ${0} [URL]"
        menu "  DATE=20241025 ${0}"
        echo
        menu "环境变量："
        menu "  MAX_CONCURRENCY=4"
        menu "  CONNECT_TIMEOUT=20"
        menu "  MAX_TIME=300"
        echo
        exit 0
    fi

    if [[ $# -eq 0 ]]; then
        # 交互模式
        show_welcome
        get_paper_choice
        get_download_date
        show_download_info
        confirm_download

        if [[ "${DOWNLOAD_MODE}" == "daily" ]]; then
            process_single_day "${DATE_INPUT}"
        elif [[ "${DOWNLOAD_MODE}" == "monthly" ]]; then
            local year="${DATE_INPUT:0:4}"
            local month="${DATE_INPUT:4:2}"
            
            log "开始 ${year}年${month}月 的整月下载任务..."
            
            for day_num in $(seq -w 1 31); do
                local current_date="${year}${month}${day_num}"
                
                # 检查日期是否属于当前月份 (兼容 macOS 和 Linux)
                local current_month
                current_month=$(date -j -f "%Y%m%d" "${current_date}" "+%m" 2>/dev/null || date -d "${current_date}" "+%m" 2>/dev/null)
                
                if [[ "${current_month}" != "${month}" ]]; then
                    continue
                fi
                
                process_single_day "${current_date}"
            done
            
            echo
            ok "整月下载任务完成。"
        fi
    else
        # 命令行模式
        local PAGE_SRC="${1:-}"
        local DATE="${DATE:-$(date +%Y%m%d)}"

        if [[ "${PAGE_SRC}" =~ /xmwb/ ]]; then
            PAPER_CODE="xmwb"; PAPER_NAME="厦门晚报"; PAPER_DIR="xiamen_evening"
        else
            PAPER_CODE="xmrb"; PAPER_NAME="厦门日报"; PAPER_DIR="xiamen_daily"
        fi

        process_single_day "${DATE}"
    fi
}

main "$@"
