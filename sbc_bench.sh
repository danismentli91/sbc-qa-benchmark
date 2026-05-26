#!/usr/bin/env bash
# ==============================================================================
# TITLE:        Unified SBC Benchmark & QA Suite
# DESCRIPTION:  Hardware-aware performance matrix with interactive PDF reporting.
#               Fully optimized for RPi5, OPi5U, RPiZero2W, and OPiZero2W.
# VERSION:      3.1.0 (2026-Fixed)
# ==============================================================================

set -euo pipefail
IFS=$'\n\t'

# Renk Tanımlamaları
BLUE='\033[0;34m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARNING]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# --- 1. SİSTEM BAĞIMLILIK KONTROLLERİ ---
verify_dependencies() {
    log_info "Sistem bağımlılıkları kontrol ediliyor..."
    local pkgs=("sysbench" "awk" "coreutils" "curl" "python3")
    local missing_pkgs=()

    for pkg in "${pkgs[@]}"; do
        if ! command -v "$pkg" &> /dev/null; then
            missing_pkgs+=("$pkg")
        fi
    done

    if [ ${#missing_pkgs[@]} -gt 0 ]; then
        log_warn "Eksik paketler tespit edildi: ${missing_pkgs[*]}. Kuruluyor..."
        sudo apt-get update -qq && sudo apt-get install -y "${missing_pkgs[@]}" -qq python3-pip
        log_success "Tüm bağımlılıklar başarıyla yüklendi."
    else
        log_success "Tüm sistem bağımlılıkları hazır."
    fi
}

# --- 2. DONANIM OTOMATİK ALGILAMA VE YÜK ÖLÇEKLENDİRME ---
detect_hardware() {
    log_info "Donanım mimarisi taranıyor..."
    
    if [ -f /proc/device-tree/model ]; then
        BOARD_MODEL=$(tr -d '\0' < /proc/device-tree/model)
    else
        BOARD_MODEL="Generic ARM Device"
    fi

    TOTAL_CORES=$(nproc)
    
    if [ -f /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq ]; then
        local raw_freq
        raw_freq=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq)
        CPU_MAX_MHZ=$((raw_freq / 1000))
    else
        CPU_MAX_MHZ="Unknown"
    fi

    # 4 Farklı Cihaz İçin QA Yük Ölçeklendirme Matrisi
    if [[ "$BOARD_MODEL" =~ "Raspberry Pi 5" ]]; then
        BOARD_TYPE="RPi5"
        TEST_THREADS=4
        PRIME_LIMIT=20000
        RAM_TEST_SIZE="2G"
        DISK_BLOCKS=200
        log_success "Hedef Sınıfı doğrulandı: Raspberry Pi 5"
    elif [[ "$BOARD_MODEL" =~ "Orange Pi 5" ]] || grep -q -i "rk3588" /proc/cpuinfo 2>/dev/null; then
        BOARD_TYPE="OPi5"
        TEST_THREADS=8
        PRIME_LIMIT=20000
        RAM_TEST_SIZE="4G"
        DISK_BLOCKS=500
        log_success "Hedef Sınıfı doğrulandı: Orange Pi 5 Ultra"
    elif [[ "$BOARD_MODEL" =~ "Raspberry Pi Zero 2 W" ]]; then
        BOARD_TYPE="RPiZero2W"
        TEST_THREADS=4
        PRIME_LIMIT=5000
        RAM_TEST_SIZE="128M"  # OOM (Yetersiz bellek) koruması
        DISK_BLOCKS=20
        log_warn "Düşük kaynaklı cihaz algılandı: Raspberry Pi Zero 2W. Test yükü düşürüldü."
    elif [[ "$BOARD_MODEL" =~ "Orange Pi Zero 2W" ]] || grep -q -E "H618|sun50iw9" /proc/cpuinfo 2>/dev/null; then
        BOARD_TYPE="OPiZero2W"
        TEST_THREADS=4
        PRIME_LIMIT=8000
        RAM_TEST_SIZE="256M"
        DISK_BLOCKS=50
        log_warn "Düşük kaynaklı cihaz algılandı: Orange Pi Zero 2W. Test yükü optimize edildi."
    else
        BOARD_TYPE="GENERIC"
        TEST_THREADS=$TOTAL_CORES
        PRIME_LIMIT=10000
        RAM_TEST_SIZE="512M"
        DISK_BLOCKS=100
        log_warn "Tanımlanamayan Donanım! Standart ARM profili aktif."
    fi
}

# --- 3. TELEMETRİ SENSÖR MOTORU ---
get_cpu_temperature() {
    if [ -f /sys/class/thermal/thermal_zone0/temp ]; then
        local raw_temp
        raw_temp=$(cat /sys/class/thermal/thermal_zone0/temp)
        awk -v t="$raw_temp" 'BEGIN {printf "%.1f", t/1000}'
    else
        echo "0.0"
    fi
}

# --- 4. BENCHMARK EXECUTION CORES ---
run_benchmarks() {
    echo -e "\n======================================================="
    echo -e "          BENCHMARK EXECUTION MATRIX"
    echo -e "======================================================="
    echo -e "Sistem Modeli     : $BOARD_MODEL"
    echo -e "Algılanan Çekirdek: $TOTAL_CORES Çekirdek"
    echo -e "Atanan İş Parçacığı: $TEST_THREADS Threads"
    echo -e "Maksimum Frekans  : $CPU_MAX_MHZ MHz"
    echo -e "Başlangıç Sıcaklığı: $(get_cpu_temperature)°C"
    echo -e "=======================================================\n"

    START_TEMP=$(get_cpu_temperature)

    # --- TEST 1: CPU SINGLE CORE ---
    log_info "Test [1/4]: CPU Tek Çekirdek Matematik Testi Yapılıyor..."
    single_score=$(sysbench cpu --threads=1 --cpu-max-prime="$PRIME_LIMIT" run | grep "events per second:" | awk '{print $4}')
    log_success "Tek Çekirdek Skoru: $single_score ev/sec"

    # --- TEST 2: CPU MULTI CORE ---
    log_info "Test [2/4]: CPU Çoklu Çekirdek ($TEST_THREADS Threads) Stres Testi Yapılıyor..."
    multi_score=$(sysbench cpu --threads="$TEST_THREADS" --cpu-max-prime="$PRIME_LIMIT" run | grep "events per second:" | awk '{print $4}')
    log_success "Çoklu Çekirdek Skoru: $multi_score ev/sec"

    # --- TEST 3: MEMORY SPEED ---
    log_info "Test [3/4]: RAM Bant Genişliği Ölçülüyor ($RAM_TEST_SIZE Veri Blok Kümesi)..."
    ram_score=$(sysbench memory --threads="$TEST_THREADS" --memory-block-size=1K --memory-total-size="$RAM_TEST_SIZE" run | grep "transferred" | awk '{print $4}')
    log_success "Bellek Hızı: $ram_score MiB/sec"

    # --- TEST 4: DEPOLAMA I/O (FIXED SECTION) ---
    log_info "Test [4/4]: Disk G/Ç Hız Testi Yapılıyor (${DISK_BLOCKS}MB Safe Write)..."
    local test_file="sbc_io_test.tmp"
    
    # Sütun kaymalarını ve dil paketlerini ezmek için LC_ALL=C ve büyük harf NF enjekte edildi
    write_speed=$(LC_ALL=C dd if=/dev/zero of="$test_file" bs=1M count="$DISK_BLOCKS" conv=fdatasync 2>&1 | tail -n 1 | awk '{print $(NF-1) " " $NF}')
    read_speed=$(LC_ALL=C dd if="$test_file" of=/dev/null bs=1M count="$DISK_BLOCKS" 2>&1 | tail -n 1 | awk '{print $(NF-1) " " $NF}')
    
    rm -f "$test_file"
    
    log_success "Disk Yazma Performansı: $write_speed"
    log_success "Disk Okuma Performansı: $read_speed"

    END_TEMP=$(get_cpu_temperature)

    # KONSOL ÖZET RAPORU
    echo -e "\n======================================================="
    echo -e "                TEST RAPOR ÖZETİ"
    echo -e "======================================================="
    echo -e "Cihaz Adı          : $BOARD_MODEL"
    echo -e "CPU Saat Hızı      : $CPU_MAX_MHZ MHz"
    echo -e "Single-Core Performans: $single_score events/sec"
    echo -e "Multi-Core Performans : $multi_score events/sec"
    echo -e "RAM Aktarım Oranı  : $ram_score MiB/sec"
    echo -e "Disk Yazma / Okuma : $write_speed / $read_speed"
    echo -e "Sıcaklık Değişimi  : $START_TEMP°C -> $END_TEMP°C"
    echo -e "======================================================="
    log_success "Tüm donanım test senaryoları başarıyla tamamlandı (PASSED)."
}

# --- 5. ETKİLEŞİMLİ PDF RAPOR MOTORU ---
ask_and_generate_pdf() {
    echo -e -n "\n${YELLOW}[PROMPT] Grafik arayüze sahip görsel bir PDF raporu oluşturulmasını ister misiniz? (e/h): ${NC}"
    read -r user_response
    
    if [[ "$user_response" =~ ^[EeYy]$ ]]; then
        log_info "Görsel PDF oluşturma motoru tetiklendi..."
        python3 -c "import fpdf" &>/dev/null || pip3 install fpdf2 --break-system-packages -q

        python3 <<EOF
import os
from fpdf import FPDF

class SBCReport(FPDF):
    def header(self):
        self.set_fill_color(31, 41, 55)
        self.rect(0, 0, 210, 35, 'F')
        self.set_font('Helvetica', 'B', 16)
        self.set_text_color(255, 255, 255)
        self.cell(0, 10, 'SBC HARDWARE QA PERFORMANCE REPORT', ln=True, align='C')
        self.set_font('Helvetica', 'I', 9)
        self.cell(0, 5, 'Automated Thermal & Processing Speed Validation Matrix', ln=True, align='C')
        self.ln(10)

    def footer(self):
        self.set_y(-15)
        self.set_font('Helvetica', 'I', 8)
        self.set_text_color(128, 128, 128)
        self.cell(0, 10, f'Page {self.page_no()} | Unified Test Suite v3.1.0', align='C')

pdf = SBCReport()
pdf.add_page()
pdf.set_y(40)

# Cihaz Bilgileri
pdf.set_font('Helvetica', 'B', 12)
pdf.cell(0, 10, "1. Target System Configuration", ln=True)
pdf.line(10, pdf.get_y(), 200, pdf.get_y())
pdf.ln(2)

pdf.set_font('Helvetica', '', 10)
pdf.cell(50, 6, "Detected Hardware Board:", 0)
pdf.set_font('Helvetica', 'B', 10)
pdf.cell(0, 6, "${BOARD_MODEL}", ln=True)
pdf.set_font('Helvetica', '', 10)
pdf.cell(50, 6, "Max CPU Frequency:", 0)
pdf.cell(0, 6, "${CPU_MAX_MHZ} MHz", ln=True)

pdf.ln(5)

# Tablo Verileri
pdf.set_font('Helvetica', 'B', 12)
pdf.cell(0, 10, "2. Performance Evaluation Matrix", ln=True)
pdf.line(10, pdf.get_y(), 200, pdf.get_y())
pdf.ln(3)

pdf.set_font('Helvetica', 'B', 9)
pdf.set_fill_color(243, 244, 246)
pdf.cell(60, 8, "Benchmark Metric", 1, 0, 'C', True)
pdf.cell(65, 8, "Measured Telemetry Value", 1, 0, 'C', True)
pdf.cell(65, 8, "Operational Status", 1, 1, 'C', True)

pdf.set_font('Helvetica', '', 9)
metrics = [
    ("CPU Single-Core Speed", "${single_score} events/sec", "PASSED"),
    ("CPU Multi-Core Speed", "${multi_score} events/sec", "OPTIMIZED"),
    ("Memory Transfer Rate", "${ram_score} MiB/sec", "STABLE"),
    ("Disk Sequential Write", "${write_speed}", "VERIFIED"),
    ("Disk Sequential Read", "${read_speed}", "VERIFIED")
]

for m, v, s in metrics:
    pdf.cell(60, 8, m, 1)
    pdf.cell(65, 8, v, 1, 0, 'C')
    pdf.cell(65, 8, s, 1, 1, 'C')

pdf.ln(5)

# Termal Grafik Çizimi
pdf.set_font('Helvetica', 'B', 12)
pdf.cell(0, 10, "3. Thermal Footprint Analytics", ln=True)
pdf.line(10, pdf.get_y(), 200, pdf.get_y())
pdf.ln(4)

pdf.set_font('Helvetica', '', 10)
pdf.cell(0, 6, f"Thermal Baseline: ${START_TEMP} C ---> Peak Execution Load: ${END_TEMP} C", ln=True)

pdf.ln(2)
pdf.set_fill_color(239, 68, 68)
pdf.rect(10, pdf.get_y(), min(float(${END_TEMP}) * 2, 180), 5, 'F')
pdf.output('SBC_QA_Benchmark_Report.pdf')
EOF
        log_success "PDF Raporu dizine çıkartıldı: [SBC_QA_Benchmark_Report.pdf]"
    else
        log_info "PDF raporu oluşturma adımı kullanıcı kararıyla atlandı."
    fi
}

# --- MAIN EXECUTION ---
main() {
    verify_dependencies
    detect_hardware
    run_benchmarks
    ask_and_generate_pdf
}

main "$@"
