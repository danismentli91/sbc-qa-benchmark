#!/usr/bin/env bash
# ==============================================================================
# TITLE:        Unified SBC Benchmark Suite
# DESCRIPTION:  Cross-platform CPU, Memory, and Disk IO benchmark automation tool
#               optimized for Raspberry Pi 5 (BCM2712) and Orange Pi 5 Ultra (RK3588).
# AUTHOR:       QA & Automation Engineering Spec
# VERSION:      2.0.0 (2026)
# ==============================================================================

# Hata yakalama modlarını aktif et (Tester koruması)
set -euo pipefail
IFS=$'\n\t'

# Renk Tanımlamaları (Loglama için)
BLUE='\033[0;34m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARNING]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# --- 1. ÖN KOŞUL VE BAĞIMLILIK KONTROLLERİ (Sanity Check) ---
verify_dependencies() {
    log_info "Sistem bağımlılıkları kontrol ediliyor..."
    local pkgs=("sysbench" "awk" "coreutils" "curl")
    local missing_pkgs=()

    for pkg in "${pkgs[@]}"; do
        if ! command -v "$pkg" &> /dev/null; then
            missing_pkgs+=("$pkg")
        fi
    done

    if [ ${#missing_pkgs[@]} -gt 0 ]; then
        log_warn "Eksik paketler tespit edildi: ${missing_pkgs[*]}. Kuruluyor..."
        sudo apt-get update -qq && sudo apt-get install -y "${missing_pkgs[@]}" -qq
        log_success "Tüm bağımlılıklar başarıyla yüklendi."
    else
        log_success "Tüm sistem bağımlılıkları hazır."
    fi
}

# --- 2. DONANIM OTOMATİK ALGILAMA (Hardware Auto-Discovery) ---
detect_hardware() {
    log_info "Donanım mimarisi taranıyor..."
    
    # Cihaz modelini oku
    if [ -f /proc/device-tree/model ]; then
        BOARD_MODEL=$(tr -d '\0' < /proc/device-tree/model)
    else
        BOARD_MODEL="Unknown ARM Device"
    fi

    # Çekirdek sayısını dinamik al
    TOTAL_CORES=$(nproc)
    
    # CPU Maksimum Frekansını Oku (MHz cinsinden)
    if [ -f /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq ]; then
        local raw_freq
        raw_freq=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq)
        CPU_MAX_MHZ=$((raw_freq / 1000))
    else
        CPU_MAX_MHZ="Unknown"
    fi

    # Donanıma özel parametreleri set et (Dinamik Test Konfigürasyonu)
    if [[ "$BOARD_MODEL" =~ "Raspberry Pi 5" ]]; then
        BOARD_TYPE="RPi5"
        TEST_THREADS=4
        log_success "Hedef Cihaz Sınıfı: Raspberry Pi 5 (Broadcom BCM2712)"
    elif [[ "$BOARD_MODEL" =~ "Orange Pi 5" ]] || grep -q -i "rk3588" /proc/cpuinfo 2>/dev/null; then
        BOARD_TYPE="OPi5"
        TEST_THREADS=8
        log_success "Hedef Cihaz Sınıfı: Orange Pi 5 Serisi (Rockchip RK3588)"
    else
        BOARD_TYPE="GENERIC"
        TEST_THREADS=$TOTAL_CORES
        log_warn "Tanımlanamayan Donanım! Genel ARM profili uygulanıyor. Thread: $TEST_THREADS"
    fi
}

# --- 3. TELEMETRİ FONKSİYONU (Sıcaklık Okuma Engine) ---
get_cpu_temperature() {
    if [ "$BOARD_TYPE" = "RPi5" ] && command -v vcgencmd &> /dev/null; then
        vcgencmd measure_temp | awk -F'=' '{print $2}' | tr -d "'C"
    elif [ -f /sys/class/thermal/thermal_zone0/temp ]; then
        local raw_temp
        raw_temp=$(cat /sys/class/thermal/thermal_zone0/temp)
        awk -v t="$raw_temp" 'BEGIN {printf "%.1f", t/1000}'
    else
        echo "0.0"
    fi
}

# --- 4. TEST SÜREÇLERİ (Execution Phase) ---
run_benchmarks() {
    echo -e "\n======================================================="
    echo -e "          BENCHMARK EXECUTION MATRIX"
    echo -e "======================================================="
    echo -e "Sistem Modeli     : $BOARD_MODEL"
    echo -e "Algılanan Çekirdek: $TOTAL_CORES Çekirdek"
    echo -e "Atanan İş Parçacığı: $TEST_THREADS Threads"
    echo -e "En Yüksek Frekans : $CPU_MAX_MHZ MHz"
    echo -e "Başlangıç Sıcaklığı: $(get_cpu_temperature)°C"
    echo -e "=======================================================\n"

    # --- TEST 1: CPU TEK ÇEKİRDEK (Math & Prime Calculation) ---
    log_info "Test [1/4]: CPU Tek Çekirdek Matematik Performans Testi Başlatılıyor..."
    local single_score
    single_score=$(sysbench cpu --threads=1 --cpu-max-prime=20000 run | grep "events per second:" | awk '{print $4}')
    log_success "Tek Çekirdek Skoru: $single_score ev/sec | Sıcaklık: $(get_cpu_temperature)°C"

    # --- TEST 2: CPU ÇOKLU ÇEKİRDEK (Dinamik Thread Ölçekleme) ---
    log_info "Test [2/4]: CPU Çoklu Çekirdek ($TEST_THREADS Threads) Stres Testi Başlatılıyor..."
    local multi_score
    multi_score=$(sysbench cpu --threads="$TEST_THREADS" --cpu-max-prime=20000 run | grep "events per second:" | awk '{print $4}')
    log_success "Çoklu Çekirdek Skoru: $multi_score ev/sec | Sıcaklık: $(get_cpu_temperature)°C"

    # --- TEST 3: BELLEK (RAM Bant Genişliği ve Gecikme) ---
    log_info "Test [3/4]: RAM Okuma/Yazma Bant Genişliği Testi Başlatılıyor..."
    local ram_score
    ram_score=$(sysbench memory --threads="$TEST_THREADS" --memory-block-size=1K --memory-total-size=10G run | grep "transferred" | awk '{print $4 " " $5}')
    log_success "Bellek Hızı: $ram_score | Sıcaklık: $(get_cpu_temperature)°C"

    # --- TEST 4: DEPOLAMA (I/O Hız Testi - Safe Write) ---
    log_info "Test [4/4]: Disk G/Ç (I/O) Hız Testi Yapılıyor (200MB Safe Block Write)..."
    local test_file="sbc_io_test.tmp"
    
    # I/O Yazma Ölçümü
    local write_speed
    write_speed=$(dd if=/dev/zero of="$test_file" bs=1M count=200 conv=fdatasync 2>&1 | tail -n 1 | awk '{print $(nf-1) " " $NF}')
    
    # I/O Okuma Ölçümü
    local read_speed
    read_speed=$(dd if="$test_file" of=/dev/null bs=1M count=200 2>&1 | tail -n 1 | awk '{print $(nf-1) " " $NF}')
    
    # Temizlik (İz bırakmama ilkesi)
    rm -f "$test_file"
    
    log_success "Disk Yazma Performansı: $write_speed"
    log_success "Disk Okuma Performansı: $read_speed"

    # --- FINAL REPORT ---
    echo -e "\n======================================================="
    echo -e "                TEST RAPOR ÖZETİ"
    echo -e "======================================================="
    echo -e "Cihaz Adı          : $BOARD_MODEL"
    echo -e "CPU Saat Hızı      : $CPU_MAX_MHZ MHz"
    echo -e "Single-Core Performans: $single_score events/sec"
    echo -e "Multi-Core Performans : $multi_score events/sec"
    echo -e "RAM Aktarım Oranı  : $ram_score"
    echo -e "Disk Yazma / Okuma : $write_speed / $read_speed"
    echo -e "Bitiş Sıcaklığı    : $(get_cpu_temperature)°C"
    echo -e "======================================================="
    log_success "Tüm test senaryoları başarıyla tamamlandı (PASSED)."
}

# --- ANA EXECUTION KONTROLÜ ---
main() {
    verify_dependencies
    detect_hardware
    run_benchmarks
}

main "$@"


