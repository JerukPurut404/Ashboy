#!/usr/bin/env bash
# tests/test_oam_gen.sh - checks the sprite selection cache while OAM changes
# in the middle of a frame.
#
# Every line is rendered twice from the same state: first with
# GB_SPRITE_SCAN_CACHE=1 (cached selection), then with GB_SPRITE_SCAN_CACHE=0
# (per-line scan, the reference). Between lines the test does random CPU
# writes to OAM, CPU writes of the value already there, DMA from new data, and
# DMA of identical data. Both rendered lines must match exactly. The two
# same-value cases must leave PPU_OAM_GEN unchanged.
#
# Usage: bash tests/test_oam_gen.sh [frames] [seed]
#   frames  number of frames (default 30, about 4300 lines)
#   seed    RANDOM seed (default 4242)
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || exit 1
FRAMES=${1:-30}
SEED=${2:-4242}
[[ $FRAMES =~ ^[0-9]+$ ]] && (( FRAMES > 0 )) || { echo "FAIL: frames must be a positive number"; exit 1; }
[[ $SEED =~ ^[0-9]+$ ]] || { echo "FAIL: seed must be a number"; exit 1; }
cd "$ROOT" || exit 1
source ashboy/gameboy.sh || { echo "FAIL: cannot load ashboy/gameboy.sh"; exit 1; }
gameboy_init
RANDOM=$SEED

checks=0; fails=0; events=0; rebuilds=0; sprite_lines=0
cur_frame=0; cur_line=0
POOL=(0 8 16 20 24 30 40 50 64 80 96 120 136 144 152 160 168 255)

# Sets PICK to a random byte. Half the time it comes from POOL, so sprite Y
# values often land on screen lines.
pick_byte() {
    if (( RANDOM % 2 )); then
        PICK=$(( RANDOM % 256 ))
    else
        PICK=${POOL[RANDOM % ${#POOL[@]}]}
    fi
}

# check FLAG MESSAGE: FLAG 0 means the check passed.
check() {
    checks=$(( checks + 1 ))
    if (( $1 != 0 )); then
        fails=$(( fails + 1 ))
        (( fails <= 10 )) && printf 'FAIL: %s (frame %d line %d)\n' "$2" "$cur_frame" "$cur_line"
    fi
}

# One random OAM event, placed between two scanlines.
event() {
    local a v i g0
    events=$(( events + 1 ))
    case $(( RANDOM % 4 )) in
        0)  # CPU write of a random byte (may or may not change OAM)
            a=$(( 65024 + RANDOM % 160 ))
            pick_byte
            mmu_write8 "$a" "$PICK"
            ;;
        1)  # CPU write of the byte already there: must not bump the generation
            a=$(( 65024 + RANDOM % 160 ))
            mmu_read8 "$a"; v=$REPLY
            g0=$PPU_OAM_GEN
            mmu_write8 "$a" "$v"
            check $(( PPU_OAM_GEN != g0 )) "same-value CPU write bumped PPU_OAM_GEN"
            ;;
        2)  # DMA from a page of new random bytes (source page 0xC2)
            for (( i = 0; i < 160; i++ )); do
                pick_byte
                mmu_write8 $(( 0xC200 + i )) "$PICK"
            done
            mmu_write8 65350 194
            ;;
        3)  # DMA of the OAM contents already there (source page 0xC3): must not bump
            for (( i = 0; i < 160; i++ )); do
                mmu_read8 $(( 65024 + i ))
                mmu_write8 $(( 0xC300 + i )) "$REPLY"
            done
            g0=$PPU_OAM_GEN
            mmu_write8 65350 195
            check $(( PPU_OAM_GEN != g0 )) "identical DMA bumped PPU_OAM_GEN"
            ;;
    esac
}

# Renders line LY with the cache and with the direct scan, then compares them.
render_both() {
    local ly=$1 on off pg ph
    PPU_LY=$ly
    pg=$_PPU_SCAN_GEN; ph=$_PPU_SCAN_H
    GB_SPRITE_SCAN_CACHE=1
    ppu_render_scanline
    on=${PPU_FRAMEBUFFER[ly]}
    if (( _PPU_SCAN_GEN != pg || _PPU_SCAN_H != ph )); then
        rebuilds=$(( rebuilds + 1 ))
    fi
    if (( ${_PPU_SCAN_N[ly]:-0} > 0 )); then
        sprite_lines=$(( sprite_lines + 1 ))
    fi
    check $(( _PPU_SCAN_GEN != PPU_OAM_GEN )) "cache generation does not match PPU_OAM_GEN after a render"
    GB_SPRITE_SCAN_CACHE=0
    ppu_render_scanline
    off=${PPU_FRAMEBUFFER[ly]}
    GB_SPRITE_SCAN_CACHE=1
    if [[ $on == "$off" ]]; then
        check 0 "cached line matches direct scan"
    else
        check 1 "cached line differs from direct scan"
    fi
}

# Random palettes, OAM and background data, written through the CPU path.
for (( i = 0; i < 160; i++ )); do pick_byte; mmu_write8 $(( 65024 + i )) "$PICK"; done
for (( i = 0; i < 2048; i++ )); do pick_byte; mmu_write8 $(( 0x8000 + i )) "$PICK"; done
for (( i = 0; i < 1024; i++ )); do pick_byte; mmu_write8 $(( 0x9800 + i )) "$PICK"; done

for (( f = 0; f < FRAMES; f++ )); do
    cur_frame=$f
    pick_byte; PPU_BGP=$PICK
    pick_byte; PPU_OBP0=$PICK
    pick_byte; PPU_OBP1=$PICK
    # Background on, sprites on, 8x8 or 8x16. The window stays off (bit 5 clear).
    if (( RANDOM % 2 )); then PPU_LCDC=$(( 0x97 )); else PPU_LCDC=$(( 0x93 )); fi
    for (( ly = 0; ly < 144; ly++ )); do
        cur_line=$ly
        # Sometimes flip the sprite height mid-frame.
        if (( RANDOM % 8 == 0 )); then PPU_LCDC=$(( PPU_LCDC ^ 0x04 )); fi
        if (( RANDOM % 4 == 0 )); then event; fi
        render_both "$ly"
    done
done

echo "checks=$checks failed=$fails events=$events rebuilds=$rebuilds sprite_lines=$sprite_lines"
if (( fails == 0 && rebuilds > 0 && sprite_lines > 0 )); then
    echo "PASS: cached sprite selection matches the direct scan with OAM changing mid-frame"
    exit 0
fi
echo "FAIL: $fails check(s) failed, or the test did not exercise the cache (rebuilds=$rebuilds sprite_lines=$sprite_lines)"
exit 1
