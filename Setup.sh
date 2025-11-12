#!/usr/bin/env bash
# Gemini-CLI on Armbian/Debian portable installer/runner
# 原脚本 Termux 专属逻辑已做兼容，保留核心功能 + 可选 systemd

set -euo pipefail

# ==== 彩色输出 ====
RED='\033[1;31m'; GREEN='\033[1;32m'; YELLOW='\033[1;33m'
BLUE='\033[1;34m'; MAGENTA='\033[1;35m'; CYAN='\033[1;36m'
BOLD='\033[1m'; NC='\033[0m'

press_any_key(){ echo -e "${CYAN}${BOLD}>> 按任意键继续...${NC}"; read -n1 -s || true; }

# ==== 环境与路径 ====
IS_TERMUX=0
if [ "${PREFIX-}" = "/data/data/com.termux/files/usr" ]; then IS_TERMUX=1; fi

GEMINI_DIR="${HOME}/Gemini-CLI-Termux"
GEMINI_REPO="https://github.com/print-yuhuan/Gemini-CLI-Termux.git"
VENV_DIR="${GEMINI_DIR}/.venv"

# ==== 命令探测 ====
command_exists(){ command -v "$1" >/dev/null 2>&1; }

# ==== 包管理（Debian/Armbian/Ubuntu） ====
SUDO=""
if [ "$(id -u)" -ne 0 ] && command_exists sudo; then SUDO="sudo"; fi

apt_update(){
  ${SUDO} apt-get update -y
}

apt_install(){
  # 用法：apt_install pkg1 pkg2 ...
  ${SUDO} DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}

# ==== URL 打开 ====
open_url(){
  local url="$1"
  if command_exists xdg-open; then
    xdg-open "$url" >/dev/null 2>&1 || true
  else
    echo -e "${YELLOW}${BOLD}>> 无图形环境/缺少 xdg-open，请手动打开：${NC} ${url}"
  fi
}

# ==== 局域网 IPv4 ====
get_lan_ipv4(){
  local ip
  if command_exists ip; then
    ip=$(ip -4 -o addr show scope global 2>/dev/null | awk '!/ (lo|tun|ppp)/ {print $4}' | cut -d/ -f1 | head -n1)
    [ -n "$ip" ] && { echo "$ip"; return 0; }
  fi
  if command_exists ifconfig; then
    ip=$(ifconfig 2>/dev/null | awk '/inet / && $2!="127.0.0.1"{print $2; exit}')
    [ -n "$ip" ] && { echo "$ip"; return 0; }
  fi
  return 1
}

# ==== Python/venv ====
detect_python(){
  if command_exists python3; then echo "python3"; return; fi
  if command_exists python; then echo "python"; return; fi
  echo ""
}

ensure_python_and_venv(){
  echo -e "\n${CYAN}${BOLD}==== 安装依赖（Python3/venv/git/curl） ====${NC}"
  apt_update
  apt_install git curl ca-certificates python3 python3-venv python3-pip
  local PY; PY="$(detect_python)"
  if [ -z "$PY" ]; then
    echo -e "${RED}${BOLD}>> 未找到 Python，请检查 apt 源。${NC}"; exit 1
  fi
  mkdir -p "$GEMINI_DIR"
  if [ ! -d "$VENV_DIR" ]; then
    echo -e "${CYAN}${BOLD}>> 创建 Python venv...${NC}"
    "$PY" -m venv "$VENV_DIR"
  fi
  echo -e "${CYAN}${BOLD}>> 升级 pip...${NC}"
  "${VENV_DIR}/bin/python" -m pip install --upgrade pip setuptools wheel
}

clone_or_update_repo(){
  echo -e "\n${CYAN}${BOLD}==== 获取项目 ====${NC}"
  if [ -d "$GEMINI_DIR/.git" ]; then
    echo -e "${CYAN}${BOLD}>> 仓库已存在，拉取更新...${NC}"
    (cd "$GEMINI_DIR" && git fetch origin && git reset --hard origin/main)
  else
    rm -rf "$GEMINI_DIR"
    git clone "$GEMINI_REPO" "$GEMINI_DIR"
  fi
}

install_requirements(){
  echo -e "\n${CYAN}${BOLD}==== 安装 Python 依赖 ====${NC}"
  ( cd "$GEMINI_DIR"
    if [ ! -f requirements.txt ]; then
      echo -e "${RED}${BOLD}>> 缺少 requirements.txt${NC}"; exit 1
    fi
    "${VENV_DIR}/bin/python" -m pip install --no-cache-dir -r requirements.txt
  )
}

ensure_env_file(){
  if [ ! -f "${GEMINI_DIR}/.env" ]; then
    echo -e "${YELLOW}${BOLD}>> 未找到 .env，先生成一个示例：${NC}"
    cat > "${GEMINI_DIR}/.env" <<'EOF'
HOST=127.0.0.1
PORT=8888
GOOGLE_CLOUD_PROJECT=
GEMINI_AUTH_PASSWORD=123
EOF
    echo -e "${YELLOW}${BOLD}>> 已创建 ${GEMINI_DIR}/.env ，请按需在“修改配置”里改。${NC}"
  fi
}

start_service_fg(){
  echo -e "\n${CYAN}${BOLD}==== 启动服务（前台） ====${NC}"
  if [ ! -f "${GEMINI_DIR}/run.py" ]; then
    echo -e "${RED}${BOLD}>> 找不到 run.py，请先执行安装。${NC}"; press_any_key; return
  fi
  pkill -f "python.*run.py" || true
  ( cd "$GEMINI_DIR" && exec "${VENV_DIR}/bin/python" run.py )
}

relogin(){
  echo -e "\n${CYAN}${BOLD}==== 重新授权 ====${NC}"
  if [ -d "$GEMINI_DIR" ]; then
    rm -f "${GEMINI_DIR}/oauth_creds.json" || true
    echo -e "${YELLOW}${BOLD}>> 已清除旧授权文件，马上启动进行重新授权...${NC}"
    start_service_fg
  else
    echo -e "${RED}${BOLD}>> 未检测到项目目录，请先安装。${NC}"; press_any_key
  fi
}

get_env_value(){
  local key="$1"
  [ -f "${GEMINI_DIR}/.env" ] || return 0
  grep -E "^${key}=" "${GEMINI_DIR}/.env" | head -n1 | cut -d'=' -f2- | xargs
}

set_env_kv(){
  local key="$1" val="$2"
  if grep -qE "^${key}=" "${GEMINI_DIR}/.env" 2>/dev/null; then
    sed -i "s|^${key}=.*|${key}=${val}|" "${GEMINI_DIR}/.env"
  else
    echo "${key}=${val}" >> "${GEMINI_DIR}/.env"
  fi
}

config_menu(){
  while true; do
    clear
    echo -e "${CYAN}${BOLD}==== 修改配置 (.env) ====${NC}"
    echo -e "HOST: ${YELLOW}$(get_env_value HOST)${NC}"
    echo -e "PORT: ${YELLOW}$(get_env_value PORT)${NC}"
    echo -e "GOOGLE_CLOUD_PROJECT: ${YELLOW}$(get_env_value GOOGLE_CLOUD_PROJECT)${NC}"
    echo -e "GEMINI_AUTH_PASSWORD: ${YELLOW}$(get_env_value GEMINI_AUTH_PASSWORD)${NC}\n"
    echo -e "${YELLOW}0.${NC} 返回"
    echo -e "${GREEN}1.${NC} 修改 HOST (127.0.0.1 或 0.0.0.0)"
    echo -e "${GREEN}2.${NC} 修改 PORT (1-65535)"
    echo -e "${GREEN}3.${NC} 修改 GOOGLE_CLOUD_PROJECT"
    echo -e "${GREEN}4.${NC} 修改 GEMINI_AUTH_PASSWORD"
    echo -e "${GREEN}5.${NC} 显示内网地址"
    echo -ne "\n选择："; read -r ans
    case "$ans" in
      0) break;;
      1) echo -ne "新 HOST："; read -r v; [ -n "$v" ] && set_env_kv HOST "$v";;
      2) echo -ne "新 PORT："; read -r v; [[ "$v" =~ ^[0-9]+$ ]] && set_env_kv PORT "$v" || echo "端口无效";;
      3) echo -ne "新 GOOGLE_CLOUD_PROJECT："; read -r v; [ -n "$v" ] && set_env_kv GOOGLE_CLOUD_PROJECT "$v";;
      4) echo -ne "新 GEMINI_AUTH_PASSWORD："; read -r v; [ -n "$v" ] && set_env_kv GEMINI_AUTH_PASSWORD "$v";;
      5)
         ip="$(get_lan_ipv4 || true)"
         port="$(get_env_value PORT)"; port="${port:-8888}"
         if [ -n "$ip" ]; then
           echo -e "\n在客户端填入： ${GREEN}${BOLD}http://${ip}:${port}/v1${NC}\n"
         else
           echo -e "${YELLOW}${BOLD}>> 未获取到内网 IP，请确认已连接网络。${NC}"
         fi
         press_any_key;;
      *) echo "无效"; sleep 0.6;;
    esac
  done
}

google_menu(){
  while true; do
    clear
    echo -e "${CYAN}${BOLD}==== Google Cloud 快捷 ====${NC}"
    echo -e "${YELLOW}0.${NC} 返回"
    echo -e "${GREEN}1.${NC} 打开控制台（查看项目 ID）"
    echo -e "${GREEN}2.${NC} 打开 Gemini for Google Cloud API"
    echo -e "${GREEN}3.${NC} 打开 Gemini Cloud Assist API"
    echo -ne "\n选择："; read -r a
    case "$a" in
      0) break;;
      1) open_url "https://console.cloud.google.com/welcome?hl=zh_CN"; press_any_key;;
      2) open_url "https://console.cloud.google.com/apis/library/cloudaicompanion.googleapis.com?hl=zh_CN"; press_any_key;;
      3) open_url "https://console.cloud.google.com/apis/api/geminicloudassist.googleapis.com?hl=zh_CN"; press_any_key;;
      *) echo "无效"; sleep 0.5;;
    esac
  done
}

systemd_menu(){
  # 提供用户级与系统级两种安装方式
  local svc_name="gemini-cli"
  local user_unit="${HOME}/.config/systemd/user/${svc_name}.service"
  local sys_unit="/etc/systemd/system/${svc_name}.service"
  mkdir -p "$(dirname "$user_unit")"

  gen_unit_content(){
cat <<EOF
[Unit]
Description=Gemini-CLI-Termux (Armbian) Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${GEMINI_DIR}
ExecStart=${VENV_DIR}/bin/python ${GEMINI_DIR}/run.py
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
  }

  while true; do
    clear
    echo -e "${CYAN}${BOLD}==== systemd 管理 ====${NC}"
    echo -e "${YELLOW}0.${NC} 返回"
    echo -e "${GREEN}1.${NC} 安装为【用户服务】(无需 root)"
    echo -e "${GREEN}2.${NC} 启动/停止【用户服务】"
    echo -e "${GREEN}3.${NC} 开机自启开/关（用户服务）"
    echo -e "${MAGENTA}4.${NC} 安装为【系统服务】(需要 root)"
    echo -e "${MAGENTA}5.${NC} 启动/停止【系统服务】"
    echo -e "${MAGENTA}6.${NC} 开机自启开/关（系统服务）"
    echo -e "${RED}7.${NC} 卸载（用户/系统）"
    echo -ne "\n选择："; read -r a
    case "$a" in
      0) break;;
      1)
        gen_unit_content > "$user_unit"
        systemctl --user daemon-reload
        echo -e "${GREEN}${BOLD}>> 已写入用户服务：$user_unit${NC}"; press_any_key;;
      2)
        echo -e "1) 启动  2) 停止"; read -r x
        if [ "$x" = "1" ]; then systemctl --user start "$svc_name"; else systemctl --user stop "$svc_name" || true; fi
        systemctl --user status "$svc_name" --no-pager || true; press_any_key;;
      3)
        echo -e "1) 启用  2) 禁用"; read -r x
        if [ "$x" = "1" ]; then systemctl --user enable "$svc_name"; else systemctl --user disable "$svc_name"; fi
        press_any_key;;
      4)
        if [ -z "$SUDO" ] && [ "$(id -u)" -ne 0 ]; then
          echo -e "${YELLOW}${BOLD}>> 需要 root/sudo 才能安装系统服务。${NC}"; press_any_key; continue
        fi
        gen_unit_content | ${SUDO} tee "$sys_unit" >/dev/null
        ${SUDO} systemctl daemon-reload
        echo -e "${GREEN}${BOLD}>> 已写入系统服务：$sys_unit${NC}"; press_any_key;;
      5)
        echo -e "1) 启动  2) 停止"; read -r x
        if [ "$x" = "1" ]; then ${SUDO} systemctl start "$svc_name"; else ${SUDO} systemctl stop "$svc_name" || true; fi
        ${SUDO} systemctl status "$svc_name" --no-pager || true; press_any_key;;
      6)
        echo -e "1) 启用  2) 禁用"; read -r x
        if [ "$x" = "1" ]; then ${SUDO} systemctl enable "$svc_name"; else ${SUDO} systemctl disable "$svc_name"; fi
        press_any_key;;
      7)
        systemctl --user disable "$svc_name" >/dev/null 2>&1 || true
        systemctl --user stop "$svc_name"    >/dev/null 2>&1 || true
        rm -f "$user_unit"
        if [ -n "$SUDO" ] || [ "$(id -u)" -eq 0 ]; then
          ${SUDO} systemctl disable "$svc_name" >/dev/null 2>&1 || true
          ${SUDO} systemctl stop "$svc_name"    >/dev/null 2>&1 || true
          ${SUDO} rm -f "$sys_unit" || true
          ${SUDO} systemctl daemon-reload || true
        fi
        echo -e "${GREEN}${BOLD}>> 已卸载用户/系统服务（若存在）。${NC}"; press_any_key;;
      *) echo "无效"; sleep 0.5;;
    esac
  done
}

install_or_update_all(){
  ensure_python_and_venv
  clone_or_update_repo
  install_requirements
  ensure_env_file
  echo -e "\n${GREEN}${BOLD}==== 安装/更新完成 ====${NC}"
  press_any_key
}

uninstall_all(){
  echo -e "${RED}${BOLD}>> 警告：将删除 ${GEMINI_DIR} 以及可选的 systemd 项${NC}"
  echo -ne "确认继续？(y/N) "; read -r c
  if [[ "$c" =~ ^[Yy]$ ]]; then
    systemd_menu >/dev/null 2>&1 || true  # 确保用户知道服务在哪
    rm -rf "$GEMINI_DIR"
    echo -e "${GREEN}${BOLD}>> 已删除目录：${GEMINI_DIR}${NC}"
  else
    echo "已取消"
  fi
  press_any_key
}

main_menu(){
  while true; do
    clear
    echo -e "${CYAN}${BOLD}==== Gemini-CLI (Armbian) ====${NC}"
    echo -e "${YELLOW}0.${NC} 退出"
    echo -e "${GREEN}1.${NC} 安装/更新 依赖与项目"
    echo -e "${GREEN}2.${NC} 启动服务（前台）"
    echo -e "${GREEN}3.${NC} 重新授权"
    echo -e "${GREEN}4.${NC} 修改配置 (.env)"
    echo -e "${GREEN}5.${NC} Google Cloud 快捷"
    echo -e "${GREEN}6.${NC} systemd 服务管理"
    echo -e "${RED}7.${NC} 卸载"
    echo -ne "\n选择："; read -r ch
    case "$ch" in
      0) exit 0;;
      1) install_or_update_all;;
      2) start_service_fg;;
      3) relogin;;
      4) config_menu;;
      5) google_menu;;
      6) systemd_menu;;
      7) uninstall_all;;
      *) echo "无效"; sleep 0.5;;
    esac
  done
}

# ---- 入口 ----
main_menu
