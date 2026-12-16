
#!/usr/bin/env bash

###############################################################################
# UBUNTU COMPLETE SSH REPAIR TOOLKIT
# Filename: fix_ssh.sh
# Purpose: Diagnose, repair and restore OpenSSH server on Ubuntu.
# Compatible: Ubuntu 20.04, 22.04, 24.04 and newer.
###############################################################################

set -Eeuo pipefail

VERSION="2.0"
SSH_PORT=22
BACKUP_DIR="/root/ssh-repair-backups"
LOG_FILE="/var/log/ssh-repair.log"

###############################################################################
# COLORS
###############################################################################

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

###############################################################################
# LOGGING
###############################################################################

mkdir -p "$BACKUP_DIR"
touch "$LOG_FILE"

log() {
    echo "[$(date '+%F %T')] $*" | tee -a "$LOG_FILE"
}

success() {
    echo -e "${GREEN}[SUCCESS]${NC} $*"
    log "SUCCESS: $*"
}

warning() {
    echo -e "${YELLOW}[WARNING]${NC} $*"
    log "WARNING: $*"
}

error() {
    echo -e "${RED}[ERROR]${NC} $*"
    log "ERROR: $*"
}

section() {
    echo
    echo -e "${BLUE}==========================================${NC}"
    echo -e "${BLUE}$*${NC}"
    echo -e "${BLUE}==========================================${NC}"
}

###############################################################################
# ROOT CHECK
###############################################################################

if [[ "$EUID" -ne 0 ]]; then
    echo "Run this script with:"
    echo "sudo bash fix_ssh.sh"
    exit 1
fi

###############################################################################
# OPERATING SYSTEM CHECK
###############################################################################

section "CHECKING OPERATING SYSTEM"

if [[ ! -f /etc/os-release ]]; then
    error "Cannot identify operating system."
    exit 1
fi

source /etc/os-release

echo "Distribution: ${PRETTY_NAME:-Unknown}"

if [[ "${ID:-}" != "ubuntu" ]]; then
    warning "This script is designed for Ubuntu."
fi

###############################################################################
# BACKUP EXISTING SSH CONFIGURATION
###############################################################################

section "BACKING UP SSH CONFIGURATION"

if [[ -d /etc/ssh ]]; then
    BACKUP_FILE="$BACKUP_DIR/ssh-$(date +%Y%m%d-%H%M%S).tar.gz"

    tar -czf "$BACKUP_FILE" /etc/ssh

    success "Backup created: $BACKUP_FILE"
else
    warning "/etc/ssh does not exist."
fi

###############################################################################
# CHECK NETWORK
###############################################################################

section "NETWORK DIAGNOSTICS"

if command -v ip >/dev/null 2>&1; then
    ip address show
    ip route show
fi

if command -v getent >/dev/null 2>&1; then
    getent hosts archive.ubuntu.com || true
fi

###############################################################################
# UPDATE PACKAGE LISTS
###############################################################################

section "UPDATING UBUNTU PACKAGES"

export DEBIAN_FRONTEND=noninteractive

if apt-get update; then
    success "Package lists updated."
else
    warning "Package update failed. Check internet and repository access."
fi

###############################################################################
# INSTALL OPENSSH SERVER
###############################################################################

section "INSTALLING OPENSSH SERVER"

if dpkg-query -W -f='${Status}' openssh-server 2>/dev/null \
    | grep -q "install ok installed"; then

    success "OpenSSH server is already installed."

else

    apt-get install -y openssh-server

    success "OpenSSH server installed."

fi

###############################################################################
# VERIFY SSH EXECUTABLES
###############################################################################

section "CHECKING SSH EXECUTABLES"

for executable in ssh sshd ssh-keygen; do

    if command -v "$executable" >/dev/null 2>&1; then
        success "$executable found."
    else
        warning "$executable is missing."
    fi

done

###############################################################################
# VERIFY SSH CONFIGURATION DIRECTORY
###############################################################################

section "CHECKING SSH DIRECTORIES"

mkdir -p /etc/ssh
mkdir -p /run/sshd

chmod 755 /etc/ssh
chmod 755 /run/sshd

###############################################################################
# GENERATE MISSING HOST KEYS
###############################################################################

section "CHECKING SSH HOST KEYS"

ssh-keygen -A

if compgen -G "/etc/ssh/ssh_host_*_key" >/dev/null; then
    success "SSH host keys exist."
else
    error "SSH host keys could not be located."
fi

###############################################################################
# CHECK MAIN CONFIGURATION
###############################################################################

section "CHECKING SSH CONFIGURATION"

if [[ ! -f /etc/ssh/sshd_config ]]; then

    warning "Main SSH configuration is missing."

    if [[ -f /usr/share/openssh/sshd_config ]]; then
        cp /usr/share/openssh/sshd_config /etc/ssh/sshd_config
    else
        error "Default SSH configuration unavailable."
        exit 1
    fi

fi

chmod 644 /etc/ssh/sshd_config

###############################################################################
# VALIDATE SSH CONFIGURATION
###############################################################################

section "VALIDATING SSH CONFIGURATION"

if sshd -t; then
    success "SSH configuration syntax is valid."
else
    error "SSH configuration contains errors."
    echo "Review: /etc/ssh/sshd_config"
    echo "Backup: $BACKUP_DIR"
    exit 1
fi

###############################################################################
# CHECK EFFECTIVE SSH CONFIGURATION
###############################################################################

section "CHECKING EFFECTIVE SSH SETTINGS"

sshd -T 2>/dev/null | grep -E \
'^(port|addressfamily|listenaddress|permitrootlogin|passwordauthentication|pubkeyauthentication|usepam)' \
|| warning "Unable to retrieve all effective settings."

###############################################################################
# CHECK SSH SERVICE
###############################################################################

section "CHECKING SSH SERVICE"

if systemctl list-unit-files ssh.service --no-legend \
    | grep -q ssh.service; then

    success "SSH systemd service exists."

else
    warning "SSH service unit not found."
fi

###############################################################################
# ENABLE SSH SERVICE
###############################################################################

section "ENABLING SSH SERVICE"

systemctl enable ssh

success "SSH service enabled."

###############################################################################
# RESTART SSH SERVICE
###############################################################################

section "RESTARTING SSH SERVICE"

if systemctl restart ssh; then

    success "SSH service restarted."

else

    error "SSH service failed to restart."

    journalctl -u ssh -n 50 --no-pager || true

    exit 1

fi

###############################################################################
# CHECK SERVICE STATUS
###############################################################################

section "SSH SERVICE STATUS"

systemctl status ssh --no-pager || true

###############################################################################
# CHECK LISTENING PORTS
###############################################################################

section "CHECKING SSH PORT"

if command -v ss >/dev/null 2>&1; then

    ss -lntp | grep -E 'sshd|:22[[:space:]]' || true

else

    warning "The ss command is unavailable."

fi

###############################################################################
# FIREWALL CHECK
###############################################################################

section "CHECKING UFW FIREWALL"

if command -v ufw >/dev/null 2>&1; then

    UFW_STATUS="$(ufw status 2>/dev/null || true)"

    echo "$UFW_STATUS"

    if echo "$UFW_STATUS" | grep -q "Status: active"; then

        ufw allow 22/tcp

        success "SSH port 22 allowed in UFW."

    else

        warning "UFW is not active. No firewall activation performed."

    fi

else

    warning "UFW is not installed."

fi

###############################################################################
# CHECK ALTERNATIVE FIREWALLS
###############################################################################

section "CHECKING FIREWALL SERVICES"

for service in firewalld nftables; do

    if systemctl is-active --quiet "$service"; then

        warning "$service is active. Verify its rules permit SSH."

    fi

done

###############################################################################
# CHECK SSH CONFIGURATION PERMISSIONS
###############################################################################

section "CHECKING CONFIGURATION PERMISSIONS"

if [[ -f /etc/ssh/sshd_config ]]; then

    chmod 644 /etc/ssh/sshd_config

    success "sshd_config permissions checked."

fi

###############################################################################
# CHECK HOST KEY PERMISSIONS
###############################################################################

section "CHECKING HOST KEY PERMISSIONS"

for key in /etc/ssh/ssh_host_*_key; do

    [[ -f "$key" ]] || continue

    chmod 600 "$key"

done

for key in /etc/ssh/ssh_host_*_key.pub; do

    [[ -f "$key" ]] || continue

    chmod 644 "$key"

done

success "Host key permissions checked."

###############################################################################
# CHECK PAM
###############################################################################

section "CHECKING PAM"

if [[ -f /etc/pam.d/sshd ]]; then

    success "SSH PAM configuration exists."

else

    warning "SSH PAM configuration is missing."

fi

###############################################################################
# CHECK AUTHENTICATION FILES
###############################################################################

section "CHECKING AUTHENTICATION FILES"

if [[ -f /etc/passwd ]]; then
    success "User database exists."
fi

if [[ -f /etc/shadow ]]; then
    success "Password database exists."
fi

###############################################################################
# CHECK DNS
###############################################################################

section "CHECKING DNS CONFIGURATION"

if [[ -f /etc/resolv.conf ]]; then

    cat /etc/resolv.conf

fi

###############################################################################
# CHECK HOSTNAME
###############################################################################

section "CHECKING HOSTNAME"

hostname
hostname -f 2>/dev/null || true

###############################################################################
# CHECK IPV4
###############################################################################

section "CHECKING IPV4"

ip -4 address show || true

###############################################################################
# CHECK IPV6
###############################################################################

section "CHECKING IPV6"

ip -6 address show || true

###############################################################################
# CHECK SSH LOGS
###############################################################################

section "RECENT SSH LOGS"

journalctl -u ssh -n 40 --no-pager || true

###############################################################################
# CHECK SSH PROCESS
###############################################################################

section "CHECKING SSH PROCESS"

pgrep -a sshd || warning "No sshd process found."

###############################################################################
# CHECK SSH CONFIGURATION AGAIN
###############################################################################

section "FINAL CONFIGURATION VALIDATION"

if sshd -t; then
    success "Final SSH configuration validation passed."
else
    error "Final SSH configuration validation failed."
    exit 1
fi

###############################################################################
# FINAL SERVICE TEST
###############################################################################

section "FINAL SERVICE TEST"

if systemctl is-active --quiet ssh; then

    success "SSH service is running."

else

    error "SSH service is not running."

fi

###############################################################################
# FINAL PORT TEST
###############################################################################

section "FINAL PORT TEST"

if ss -lnt 2>/dev/null | grep -qE '(:22[[:space:]]|:22$)'; then

    success "Port 22 appears to be listening."

else

    warning "Port 22 is not visibly listening."
    warning "Check sshd_config and systemd socket activation."

fi

###############################################################################
# SUMMARY
###############################################################################

section "SSH REPAIR SUMMARY"

echo "Ubuntu: ${PRETTY_NAME:-Unknown}"
echo "SSH service: $(systemctl is-active ssh || true)"
echo "SSH enabled: $(systemctl is-enabled ssh || true)"
echo "SSH port: $SSH_PORT"
echo "Configuration: /etc/ssh/sshd_config"
echo "Backup directory: $BACKUP_DIR"
echo "Log file: $LOG_FILE"

echo
echo "IMPORTANT:"
echo "1. Check your cloud firewall or security group."
echo "2. Check that TCP port 22 is permitted externally."
echo "3. Test SSH from another computer."
echo "4. Keep your existing SSH session open while testing."
echo "5. Do not enable root/password login unnecessarily."

###############################################################################
# COMPLETION
###############################################################################

if systemctl is-active --quiet ssh && sshd -t; then

    echo
    success "SSH REPAIR COMPLETED."
    echo "SSH server is running and configuration is valid."

else

    echo
    error "SSH REPAIR INCOMPLETE."
    echo "Review the logs for additional errors."

fi

echo
echo "Repair log: $LOG_FILE"
echo "Backup directory: $BACKUP_DIR"

exit 0
