#!/usr/bin/env bash
# test_ansi_equiv.sh [cases] [seed]
# The plain ANSI form (GB_ANSI_RLE=0) and the run-length form (GB_ANSI_RLE=1)
# must decode to the same terminal cell grid, and that grid must match the
# framebuffer. Random framebuffers only: runs, per-cell noise and flat colours.
set -u
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
CASES=${1:-30}
RANDOM=${2:-4321}

source "$ROOT/ashboy/gameboy.sh" || exit 1
gameboy_init
CART_TITLE="TEST"
HUD_TEXT="frame 1 | test"
TAIL_EXP=" [AshBoy] TEST | frame 1 | test"$'\e[K'
SEQ_HOME=$'\e[H'
A38=$'\e[38;2;'
A48=$'\e[48;2;'
A0=$'\e[0m'
GLYPH='▀'
DEC_ERR=""

# Decode one terminal line into "fg|bg;" tokens, one per glyph. Result: DEC_OUT.
decode_line() {
    local s=$1 out="" fg="" bg="" e
    while [[ -n $s ]]; do
        case $s in
            "$A38"*)   e=${s%%m*}; fg=${e#"$A38"}; s=${s:${#e}+1} ;;
            "$A48"*)   e=${s%%m*}; bg=${e#"$A48"}; s=${s:${#e}+1} ;;
            "$A0"*)    fg=""; bg=""; s=${s:${#A0}} ;;
            "$GLYPH"*) out+="$fg|$bg;"; s=${s:${#GLYPH}} ;;
            *)         DEC_ERR=${s:0:16}; return 1 ;;
        esac
    done
    DEC_OUT=$out
}

# Decode the grid rows of one frame's output. Result: DEC_ROWS[0..nrows-1].
decode_frame() {
    local out=$1 nrows=$2 r=0 line
    DEC_ROWS=()
    while (( r < nrows )) && IFS= read -r -d $'\n' line; do
        line=${line#"$SEQ_HOME"}
        decode_line "$line" || return 1
        DEC_ROWS[r]=$DEC_OUT
        r=$(( r + 1 ))
    done <<< "$out"
    (( r == nrows ))
}

# Expected token for each colour pair, decoded from the LUT itself.
declare -a EXP_TOK=() EXP_ROWS=()
for (( i = 0; i < 16; i++ )); do
    decode_line "${DMG_LUT[i]}" || { echo "LUT entry $i does not decode: $DEC_ERR"; exit 1; }
    [[ -n $DEC_OUT ]] || { echo "LUT entry $i has no glyph"; exit 1; }
    EXP_TOK[i]=$DEC_OUT
done

# Expected tokens for one framebuffer row pair, sampled as the renderer does.
expected_row() {
    local top=$1 bot=$2 sx=$3 x idx s=""
    for (( x = 0; x < 160; x += sx )); do
        idx=$(( ${top:x:1} * 4 + ${bot:x:1} ))
        s+=${EXP_TOK[idx]}
    done
    EXP_ROW=$s
}

# Fill PPU_FRAMEBUFFER. kind 0: runs, 1: per-cell noise, 2: one flat colour.
make_frame() {
    local kind=$1 y d n seg row flat=$(( RANDOM % 4 ))
    for (( y = 0; y < 144; y++ )); do
        row=""
        while (( ${#row} < 160 )); do
            if (( kind == 0 )); then
                d=$(( RANDOM % 4 )); n=$(( 1 + RANDOM % 12 ))
            elif (( kind == 1 )); then
                d=$(( RANDOM % 4 )); n=1
            else
                d=$flat; n=160
            fi
            printf -v seg '%*s' "$n" ''
            row+=${seg// /$d}
        done
        PPU_FRAMEBUFFER[y]=${row:0:160}
    done
}

fails=0; checks=0; bytes_plain=0; bytes_rle=0
for (( c = 0; c < CASES; c++ )); do
    make_frame $(( c % 3 ))
    for scale in 1 2; do
        if (( scale == 1 )); then sx=2; sy=4; else sx=1; sy=2; fi
        half=$(( sy / 2 )); nrows=$(( 144 / sy ))
        for (( r = 0; r < nrows; r++ )); do
            y=$(( r * sy ))
            expected_row "${PPU_FRAMEBUFFER[y]}" "${PPU_FRAMEBUFFER[y + half]}" "$sx"
            EXP_ROWS[r]=$EXP_ROW
        done
        GB_ANSI_RLE=0; out_plain=$(ppu_present_ansi "$scale")
        GB_ANSI_RLE=1; out_rle=$(ppu_present_ansi "$scale")
        bytes_plain=$(( bytes_plain + ${#out_plain} ))
        bytes_rle=$(( bytes_rle + ${#out_rle} ))
        for mode in plain rle; do
            if [[ $mode == plain ]]; then out=$out_plain; else out=$out_rle; fi
            checks=$(( checks + 1 ))
            ok=1
            [[ $out == "$SEQ_HOME"* ]] || ok=0
            [[ $out == *"$TAIL_EXP" ]] || ok=0
            if ! decode_frame "$out" "$nrows"; then
                ok=0
                echo "decode failed case=$c scale=$scale mode=$mode: $DEC_ERR"
            else
                for (( r = 0; r < nrows; r++ )); do
                    if [[ ${DEC_ROWS[r]} != "${EXP_ROWS[r]}" ]]; then
                        ok=0
                        echo "row mismatch case=$c scale=$scale mode=$mode row=$r"
                        break
                    fi
                done
            fi
            if (( ok == 0 )); then fails=$(( fails + 1 )); fi
        done
    done
done

echo "checks=$checks failed=$fails bytes_plain=$bytes_plain bytes_rle=$bytes_rle"
if (( fails )); then exit 1; fi
exit 0
