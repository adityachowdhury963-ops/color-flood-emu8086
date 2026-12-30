; =====================================================================
;  COLOR FLOOD  -  CSE341 Microprocessors project (EMU8086)   v2
;
;  A mouse-driven flood-it puzzle drawn in 80x25 text mode.
;  Features:
;   1. Random board generation (LCG seeded from the clock, clumped colors)
;   2. Stack-based flood fill (iterative, PUSH/POP of cell positions)
;   3. Win / lose detection
;   4. Custom setup (size, colors, move limit, seed) with range checks
;   5. Undo (ring buffer of the last 5 board states)
;   6. Smart hint (color touching the most cells around your area)
;   7. Two-player mode (corners, cannot take opponent's color)
;   8. Bonus tiles (* = +2 moves, @ = bomb reshuffles 3x3 area)
;   9. Seed replay (same seed + settings = same board)
;  10. Leaderboard (best moves per board size, kept sorted by size)
;
;  Controls: click a color button / a board cell, or press 1..K.
;            U = undo, H = hint, Q or ESC = quit to menu.
;
;  Speed notes: EMU8086 runs roughly 2000 instructions per second, so
;  the engine is incremental. The board has a one-cell border, every
;  cell remembers its owner, and each player keeps a list of frontier
;  cells per color. A move only floods the newly captured cells, so a
;  whole game costs about N*N steps in total instead of N*N per move.
; =====================================================================

.model small
.stack 800h

MAXP     equ 484            ; (20+2) * (20+2) padded cells
NSNAP    equ 5              ; undo depth
SNAPSZ   equ 492            ; padded board + 8 bytes of counters
BUCKSZ   equ 800            ; one frontier list: 400 words
LBRECSZ  equ 12             ; size, moves, 9-char name, '$'
MAXLB    equ 15
BROW0    equ 2              ; screen row of cell (0,0)
BCOL0    equ 2              ; screen column of cell (0,0)
PCOL     equ 46             ; side panel column
PALROW   equ 9              ; color buttons use rows 9-10
HINTROW  equ 11             ; hint marker row
UNDOROW  equ 13
HINTBROW equ 15
QUITROW  equ 17
MSGROW   equ 19

; ---------------------------------------------------------------------
;  Macros
; ---------------------------------------------------------------------
SETCUR MACRO srow, scol
    push ax
    push bx
    push dx
    mov dh, srow
    mov dl, scol
    mov bh, 0
    mov ah, 02h
    int 10h
    pop dx
    pop bx
    pop ax
ENDM

PRINTS MACRO pmsg
    push ax
    push dx
    lea dx, pmsg
    mov ah, 09h
    int 21h
    pop dx
    pop ax
ENDM

PRINTAT MACRO prow, pcl, pstr
    push ax
    push bx
    push dx
    mov dh, prow
    mov dl, pcl
    mov bh, 0
    mov ah, 02h
    int 10h
    lea dx, pstr
    mov ah, 09h
    int 21h
    pop dx
    pop bx
    pop ax
ENDM

; Take cell DI for the current player and push it on the flood stack.
; BP = write pointer into the player's region list.
CLAIM MACRO
    LOCAL c_noopp, c_notile
    mov al, OWNV
    mov own[di], al
    mov ds:[bp], di
    add bp, 2
    mov al, inb[di]
    test al, OBIT
    jz c_noopp
    push bx                     ; it was on the opponent's frontier
    mov bx, OPPCW
    dec cnt[bx]
    pop bx
c_noopp:
    test board[di], 78h
    jz c_notile
    call TILEHIT
c_notile:
    push di
ENDM

; Look at neighbour DI of the cell being flooded:
;   same color as the move   -> claim it (it joins the area)
;   other color, not owned   -> put it on this player's frontier list
VISITN MACRO
    LOCAL v_skip, v_front
    cmp own[di], 0
    jne v_skip
    mov al, board[di]
    and al, 7
    cmp al, CURC
    jne v_front
    CLAIM
    jmp v_skip
v_front:
    mov ah, inb[di]
    test ah, PBIT
    jnz v_skip
    or ah, PBIT
    mov inb[di], ah
    add al, PC6
    xor ah, ah
    shl ax, 1
    mov si, ax
    inc cnt[si]
    mov ax, bptr[si]
    add bptr[si], 2
    mov si, ax
    mov [si], di
v_skip:
ENDM

; ---------------------------------------------------------------------
;  Data
; ---------------------------------------------------------------------
.data
N         db 14             ; board size
K         db 6              ; number of colors
WB        db 16             ; padded width as a byte
W         dw 16             ; padded width N+2
NN        dw 196            ; N*N
NN2       dw 392            ; N*N*2 (region list length when full)
PADSZ     dw 256            ; W*W
PADW      dw 128            ; words in the padded board
CELLH     db 1              ; screen rows per cell
CELLW     db 2              ; screen columns per cell (2 * CELLH)
CELLW2    dw 4              ; bytes per cell across (CELLW * 2)
ROWSTEP   dw 160            ; bytes per cell down (CELLH * 160)
MODE      db 1              ; 1 = one player, 2 = two players
TURN      db 0              ; 0 = player 1, 1 = player 2
PASSCNT   db 0
MOVESLEFT dw 0
MOVESUSED dw 0
PAR       dw 0              ; moves the greedy solver needed
RQLIMIT   dw 0              ; typed move limit (0 = automatic)
seed      dw 1
BOARDSEED dw 1
SEEDRAND  db 1
CLUMP     db 85             ; chance/256 to copy a neighbour color

CURP      db 0              ; player being flooded (0/1)
CURC      db 0              ; color being taken
OWNV      db 1              ; owner mark = player + 1
PBIT      db 1              ; frontier bit of this player
OBIT      db 2              ; frontier bit of the other player
PC6       db 0              ; player * 6
OPPCW     dw 0              ; cnt index of (other player, CURC)
REAL      db 0              ; 1 = real game (draw, stars count)
NOTILE    db 0              ; 1 = rebuilding, tiles do nothing
FORBID    db 0FFh
MYC       db 0
BESTC     db 0FFh
HINTC     db 0FFh
STARMSG   db 0
BOMBMSG   db 0
LIMMSG    db 0
NBOMB     db 0
NSTAR     db 0
PREVBTN   db 0
MVIS      db 0
S1        dw 0
S2        dw 0
ANMIN     dw 0
ANMAX     dw 0
ANEMPTY   db 0
APROMPT   dw 0
UNDOTOP   db 0
UNDOCNT   db 0
LBCNT     db 0

; attribute = background color * 16 + white text
pal       db 1Fh, 2Fh, 4Fh, 5Fh, 6Fh, 3Fh
; screen word (attribute*256 + char) for every board byte value
cellca    dw 1F20h, 2F20h, 4F20h, 5F20h, 6F20h, 3F20h, 0F20h, 0F20h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah
          dw 1F40h, 2F40h, 4F40h, 5F40h, 6F40h, 3F40h, 0F40h, 0F40h
          dw 1F2Ah, 2F2Ah, 4F2Ah, 5F2Ah, 6F2Ah, 3F2Ah, 0F2Ah, 0F2Ah

; frontier bookkeeping: index = (player*6 + color) * 2
bptr      dw 12 dup(0)      ; next free slot of each frontier list
cnt       dw 12 dup(0)      ; live frontier cells per color
rlen      dw 2 dup(0)       ; bytes used in each region list
bbase     dw 12 dup(0)      ; address of each frontier list
rlbase    dw 2 dup(0)       ; address of each region list
rcol      db 2 dup(0)       ; current color of each player's area
boff      dw 9 dup(0)       ; 3x3 neighbour offsets for bombs

inbuf     db 60, 0, 61 dup(0)
namebuf   db 10, 0, 11 dup(0)

; board byte: bits 0-2 color, bit 3 star, bits 4-6 bomb number (1-4)
board     db MAXP dup(0)
own       db MAXP dup(0)    ; 0 free, 1 player 1, 2 player 2, 3 border
inb       db MAXP dup(0)    ; frontier bits: 1 = P1 list, 2 = P2 list
orig      db MAXP dup(0)    ; copy kept while the solver runs
vofs      dw MAXP dup(0)    ; video offset of every cell
rl1       dw 400 dup(0)     ; region list of player 1 (cell indexes)
rl2       dw 400 dup(0)     ; region list of player 2
bombcol   db 36 dup(0)      ; 9 preset colors for each bomb
snaps     db NSNAP*SNAPSZ dup(0)
lb        db MAXLB*LBRECSZ dup(0)
buck      db 12*BUCKSZ dup(0)

crlf      db 13, 10, '$'
sTitle    db '=== C O L O R   F L O O D ===$'
sMenu1    db '1. New game (1 player)$'
sMenu2    db '2. Two-player game$'
sMenu3    db '3. Leaderboard$'
sMenu4    db '4. Exit$'
sMenuQ    db 'Choose 1-4 (mouse works in game)$'
sSet1     db 'NEW GAME - ONE PLAYER', 13, 10, 13, 10, '$'
sSet2     db 'NEW GAME - TWO PLAYERS', 13, 10, 13, 10, '$'
pSize     db 'Board size (6-20): $'
pColors   db 'Number of colors (3-6): $'
pLimit    db 'Move limit (1-250, 0 = automatic): $'
pSeed     db 'Seed (0-65535, Enter = random): $'
eDigits   db 'Invalid input: use digits only.', 13, 10, '$'
eRange    db 'Value out of range, try again.', 13, 10, '$'
eEmpty    db 'Please type a number.', 13, 10, '$'
sGen      db 13, 10, 'Generating board$'
sSolve    db 13, 10, 'Finding a solution$'
sDot      db '.$'
sSeedL    db 'Seed      : $'
sLeftL    db 'Moves left: $'
sUsedL    db 'Moves used: $'
sParL     db 'Par       : $'
sTurnL    db 'Turn: $'
sP1       db 'PLAYER 1 (top-left)    $'
sP2       db 'PLAYER 2 (bottom-right)$'
sCellsL   db 'Cells P1 / P2: $'
sSlash    db ' / $'
sPad      db '      $'
sPick     db 'Pick a color: click or keys 1-$'
bUndo     db '[ Undo  (U) ]', 0
bHint     db '[ Hint  (H) ]', 0
bQuit     db '[ Quit  (Q) ]', 0
sLegend   db '* star +2 moves   @ bomb$'
mNone     db '$'
mSame     db 'You already own that color.$'
mOpp      db 'Opponent holds that color.$'
mUndo     db 'Last move undone.$'
mUndoing  db 'Undoing...$'
mNoUndo   db 'Nothing to undo.$'
mHint     db 'Hint: best color marked ^^^^$'
mNoHint   db 'No color grows your area.$'
mStar     db 'Star captured! +2 moves.$'
mBomb     db 'Bomb! Nearby cells reshuffled.$'
mLimit    db 'Limit too low, raised to par.$'
mPass     db 'No growing move: turn passed.$'
mWin      db 'YOU WIN! Moves used: $'
mLose     db 'Out of moves. You lose!$'
mP1W      db 'PLAYER 1 WINS!$'
mP2W      db 'PLAYER 2 WINS!$'
mDraw     db 'IT IS A DRAW!$'
mKey      db 'Press any key...$'
mRec      db 'New record! Your name:$'
sLBT      db '=== LEADERBOARD: fewest moves per board size ===', 13, 10, 13, 10, '$'
sLBE      db '(no records yet)', 13, 10, '$'
sLB1      db '  Size $'
sLB2      db ' : $'
sLB3      db ' moves   by $'

; ---------------------------------------------------------------------
;  Code
; ---------------------------------------------------------------------
.code

main PROC
    mov ax, @data
    mov ds, ax
    mov es, ax
    cld
    mov ax, 0                   ; reset mouse driver
    int 33h
    mov word ptr rlbase[0], offset rl1
    mov word ptr rlbase[2], offset rl2
    xor bx, bx                  ; addresses of the 12 frontier lists
    mov ax, offset buck
m_bb:
    mov bbase[bx], ax
    add ax, BUCKSZ
    add bx, 2
    cmp bx, 24
    jb m_bb
menu_top:
    call MENU                   ; AL = '1'..'4'
    cmp al, '1'
    jne m_2
    mov MODE, 1
    call SETUP
    call PLAY
    jmp menu_top
m_2:
    cmp al, '2'
    jne m_3
    mov MODE, 2
    call SETUP
    call PLAY
    jmp menu_top
m_3:
    cmp al, '3'
    jne m_4
    call SHOWLB
    jmp menu_top
m_4:
    call MOUSE_HIDE
    mov ax, 0003h
    int 10h
    mov ax, 4C00h
    int 21h
main ENDP

; ===================== screen / input helpers ========================
CLS PROC
    push ax
    push bx
    push cx
    push dx
    mov ax, 0003h
    int 10h
    mov ax, 0600h               ; also blank the whole screen buffer
    mov bh, 07h
    xor cx, cx
    mov dx, 184Fh
    int 10h
    pop dx
    pop cx
    pop bx
    pop ax
    ret
CLS ENDP

CURSOR_OFF PROC
    push ax
    push cx
    mov ah, 01h
    mov cx, 2000h
    int 10h
    pop cx
    pop ax
    ret
CURSOR_OFF ENDP

CURSOR_ON PROC
    push ax
    push cx
    mov ah, 01h
    mov cx, 0607h
    int 10h
    pop cx
    pop ax
    ret
CURSOR_ON ENDP

MOUSE_SHOW PROC
    cmp MVIS, 1
    je ms_x
    push ax
    mov ax, 1
    int 33h
    pop ax
    mov MVIS, 1
ms_x:
    ret
MOUSE_SHOW ENDP

MOUSE_HIDE PROC
    cmp MVIS, 0
    je mh_x
    push ax
    mov ax, 2
    int 33h
    pop ax
    mov MVIS, 0
mh_x:
    ret
MOUSE_HIDE ENDP

WAITKEY PROC
    push ax
    mov ah, 0
    int 16h
    pop ax
    ret
WAITKEY ENDP

; AX = unsigned number to print at the cursor
PRINTNUM PROC
    push ax
    push bx
    push cx
    push dx
    mov bx, 10
    xor cx, cx
pn_div:
    xor dx, dx
    div bx
    push dx
    inc cx
    or ax, ax
    jnz pn_div
pn_out:
    pop dx
    add dl, '0'
    mov ah, 02h
    int 21h
    loop pn_out
    pop dx
    pop cx
    pop bx
    pop ax
    ret
PRINTNUM ENDP

; Write one character straight into video memory.
; DH = row, DL = column, AL = character, AH = attribute
VPUT PROC
    push ax
    push bx
    push dx
    push di
    push es
    push ax
    mov al, dh
    mov bl, 80
    mul bl                      ; AX = row * 80
    xor dh, dh
    add ax, dx                  ; + column
    shl ax, 1
    mov di, ax
    mov ax, 0B800h
    mov es, ax
    pop ax
    mov es:[di], ax
    pop es
    pop di
    pop dx
    pop bx
    pop ax
    ret
VPUT ENDP

; DH = row, DL = column, SI = zero-terminated text, AH = attribute
VSTR PROC
    push ax
    push dx
    push si
vs_l:
    mov al, [si]
    or al, al
    jz vs_e
    call VPUT
    inc dl
    inc si
    jmp vs_l
vs_e:
    pop si
    pop dx
    pop ax
    ret
VSTR ENDP

; Show a one-line message in the panel. DX = '$' string
MSG PROC
    push ax
    push bx
    push cx
    push dx
    mov dh, MSGROW
    mov dl, PCOL
    mov al, ' '
    mov bl, 07h
    mov cx, 34
    call FILLAT
    inc dh
    call FILLAT
    pop dx
    push dx
    SETCUR MSGROW, PCOL
    mov ah, 09h
    int 21h
    pop dx
    pop cx
    pop bx
    pop ax
    ret
MSG ENDP

; Paint CX copies of AL with attribute BL at row DH, column DL (BIOS)
FILLAT PROC
    push ax
    push bx
    push cx
    push ax
    mov bh, 0
    mov ah, 02h
    int 10h
    pop ax
    mov ah, 09h
    mov bh, 0
    int 10h
    pop cx
    pop bx
    pop ax
    ret
FILLAT ENDP

; ---------------------------------------------------------------------
; READNUM: read a line with INT 21h/0Ah and turn it into a number.
; Any number of digits is accepted; overflow past 65535 is detected.
; Out: AX = value, BL = 0 ok, 1 empty, 2 not digits, 3 too large
; ---------------------------------------------------------------------
READNUM PROC
    push cx
    push dx
    push si
    push di
    lea dx, inbuf
    mov ah, 0Ah
    int 21h
    PRINTS crlf
    mov cl, inbuf+1
    xor ch, ch
    xor ax, ax
    mov bl, 1
    jcxz rn_done
    xor bl, bl
    lea si, inbuf+2
rn_loop:
    mov dl, [si]
    cmp dl, '0'
    jb rn_bad
    cmp dl, '9'
    ja rn_bad
    cmp bl, 3
    je rn_next                  ; already too big, just check the rest
    sub dl, '0'
    xor dh, dh
    mov di, dx                  ; DI = digit
    mov dx, 10
    mul dx                      ; DX:AX = AX * 10
    jc rn_ovf                   ; CF = 1 when the result needs DX
    add ax, di
    jc rn_ovf
    jmp rn_next
rn_ovf:
    mov bl, 3
rn_next:
    inc si
    loop rn_loop
    jmp rn_done
rn_bad:
    mov bl, 2
rn_done:
    pop di
    pop si
    pop dx
    pop cx
    ret
READNUM ENDP

; ASKNUM: DX = prompt. Uses ANMIN, ANMAX, ANEMPTY.
; Repeats until valid. Out: AX = value, CF = 1 if left empty (allowed)
ASKNUM PROC
    push bx
    mov APROMPT, dx
an_again:
    mov dx, APROMPT
    mov ah, 09h
    int 21h
    call READNUM
    cmp bl, 1
    jne an_ne
    cmp ANEMPTY, 1
    jne an_empty
    pop bx
    stc
    ret
an_empty:
    PRINTS eEmpty
    jmp an_again
an_ne:
    cmp bl, 2
    jne an_n3
    PRINTS eDigits
    jmp an_again
an_n3:
    cmp bl, 3
    je an_range
    cmp ax, ANMIN
    jb an_range
    cmp ax, ANMAX
    ja an_range
    pop bx
    clc
    ret
an_range:
    PRINTS eRange
    jmp an_again
ASKNUM ENDP

; ===================== random numbers ================================


; ===================== random numbers ================================

; 16-bit LCG: seed = seed * 25173 + 13849 (mod 65536), full period
RAND PROC
    push dx
    mov ax, seed
    mov dx, 25173
    mul dx
    add ax, 13849
    mov seed, ax
    pop dx
    ret
RAND ENDP

; AL = color 0..K-1 from the high byte: (hi * K) / 256
RANDK PROC
    call RAND
    mov al, ah
    mul K
    mov al, ah
    ret
RANDK ENDP

; BX = random inner cell, not the start corner and without a tile
RANDCELL PROC
    push ax
    push cx
rcl_again:
    call RAND
    mov al, ah
    mul N
    mov cl, ah                  ; row
    call RAND
    mov al, ah
    mul N
    mov ch, ah                  ; column
    mov al, cl
    inc al
    mul WB
    add al, ch
    adc ah, 0
    inc ax
    mov bx, ax
    mov ax, W
    inc ax
    cmp bx, ax
    je rcl_again
    test board[bx], 78h
    jnz rcl_again
    pop cx
    pop ax
    ret
RANDCELL ENDP

; ===================== board generation (features 1, 8, 9) ===========

; W, NN, offsets ... from N
SETSIZE PROC
    push ax
    push bx
    mov al, N
    add al, 2
    mov WB, al
    xor ah, ah
    mov W, ax
    mul al
    mov PADSZ, ax
    inc ax
    shr ax, 1
    mov PADW, ax
    mov al, N
    mul al
    mov NN, ax
    shl ax, 1
    mov NN2, ax
    mov al, 43                  ; cell size: as big as fits left of the panel
    xor ah, ah                  ; h = min(22/N, (43/N)/2), at least 1
    div N
    shr al, 1
    mov bl, al
    mov al, 22
    xor ah, ah
    div N
    cmp al, bl
    jbe ss_h
    mov al, bl
ss_h:
    cmp al, 1
    jae ss_h2
    mov al, 1
ss_h2:
    mov CELLH, al
    mov bl, 160
    mul bl
    mov ROWSTEP, ax
    mov al, CELLH
    shl al, 1
    mov CELLW, al               ; w = 2h keeps cells roughly square
    xor ah, ah
    shl ax, 1
    mov CELLW2, ax
    mov bx, W                   ; 3x3 offsets for bombs
    neg bx
    dec bx
    mov boff[0], bx
    inc bx
    mov boff[2], bx
    inc bx
    mov boff[4], bx
    mov boff[6], -1
    mov boff[8], 0
    mov boff[10], 1
    mov bx, W
    dec bx
    mov boff[12], bx
    inc bx
    mov boff[14], bx
    inc bx
    mov boff[16], bx
    pop bx
    pop ax
    ret
SETSIZE ENDP

; Fill the board row by row. With chance CLUMP/256 a cell copies its
; left or upper neighbour (makes blobs), otherwise it gets a new color.
GENBOARD PROC
    push ax
    push bx
    push cx
    push dx
    push si
    push bp
    mov bp, seed
    mov bx, W
    inc bx                      ; index of cell (0,0)
    xor ch, ch                  ; row
gb_row:
    xor cl, cl                  ; column
gb_col:
    mov ax, 25173
    mul bp
    add ax, 13849
    mov bp, ax
    cmp ah, CLUMP
    jae gb_fresh
    test al, 80h
    jz gb_left
    or ch, ch                   ; wants the cell above
    jz gb_left2
gb_up:
    mov si, bx
    sub si, W
    mov al, board[si]
    jmp gb_store
gb_left:
    or cl, cl
    jz gb_up2
    mov al, board[bx-1]
    jmp gb_store
gb_left2:
    or cl, cl
    jz gb_fresh
    mov al, board[bx-1]
    jmp gb_store
gb_up2:
    or ch, ch
    jz gb_fresh
    jmp gb_up
gb_fresh:
    mov ax, bp                  ; new color from the low byte
    mul K
    mov al, ah
gb_store:
    mov board[bx], al
    inc bx
    inc cl
    cmp cl, N
    jb gb_col
    add bx, 2                   ; skip the two border cells
    inc ch
    cmp ch, N
    jb gb_row
    mov seed, bp
    pop bp
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
GENBOARD ENDP

; Place N/5 stars and N/5 bombs on random free cells
PLACETILES PROC
    push ax
    push bx
    push cx
    push dx
    push di
    mov al, N
    xor ah, ah
    mov bl, 5
    div bl
    mov NSTAR, al
    mov NBOMB, al
    mov cl, NSTAR
    xor ch, ch
pt_star:
    call RANDCELL
    or board[bx], 8
    loop pt_star
    xor dl, dl                  ; bomb number - 1
    xor di, di
pt_bomb:
    cmp dl, NBOMB
    jae pt_done
    call RANDCELL
    mov al, dl
    inc al
    mov cl, 4
    shl al, cl
    or board[bx], al
    mov cx, 9
pt_bc:
    call RANDK
    mov bombcol[di], al
    inc di
    loop pt_bc
    inc dl
    jmp pt_bomb
pt_done:
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret
PLACETILES ENDP

; Build the whole board from BOARDSEED (same seed -> same board)
BUILDBOARD PROC
    push ax
    push bx
    push si
    mov ax, BOARDSEED
    mov seed, ax
    call GENBOARD
    cmp MODE, 1
    jne bb_two
    call PLACETILES
    jmp bb_out
bb_two:
    mov al, N                   ; corners must start with different colors
    mul WB
    xor bh, bh
    mov bl, N
    add bx, ax                  ; bottom-right = N*W + N
    mov al, board[bx]
    mov si, W
    inc si
    cmp al, board[si]
    jne bb_out
    inc al
    cmp al, K
    jb bb_set
    xor al, al
bb_set:
    mov board[bx], al
bb_out:
    pop si
    pop bx
    pop ax
    ret
BUILDBOARD ENDP

; ===================== ownership bookkeeping =========================

; Clear owners, frontier lists and region lists; mark the border.
INITOWN PROC
    push ax
    push bx
    push cx
    push si
    push di
    lea di, own
    mov cx, PADW
    xor ax, ax
    rep stosw
    lea di, inb
    mov cx, PADW
    rep stosw
    lea si, bbase               ; empty frontier lists
    lea di, bptr
    mov cx, 12
    rep movsw
    mov cx, 14                  ; DI is now at cnt: clear cnt and rlen
    rep stosw
    mov al, 3
    lea di, own                 ; top border row
    mov cx, W
    rep stosb
    mov di, PADSZ               ; bottom border row
    sub di, W
    add di, offset own
    mov cx, W
    rep stosb
    mov bx, W                   ; left and right border columns
    mov cl, N
    xor ch, ch
io_side:
    mov own[bx], 3
    add bx, W
    mov own[bx-1], 3
    loop io_side
    pop di
    pop si
    pop cx
    pop bx
    pop ax
    ret
INITOWN ENDP

; Start player CURP's area from corner cell BX
SEEDCORNER PROC
    push ax
    push bx
    push si
    mov al, board[bx]
    and al, 7
    mov CURC, al
    mov al, CURP
    mov ah, 6
    mul ah
    add al, CURC
    xor ah, ah
    shl ax, 1
    mov si, ax
    mov ax, bptr[si]            ; put the corner in its own list
    add bptr[si], 2
    push si
    mov si, ax
    mov [si], bx
    pop si
    call ABSORB
    pop si
    pop bx
    pop ax
    ret
SEEDCORNER ENDP

; Rebuild owners and frontiers from the board (new game, solver, undo)
REBUILD PROC
    push ax
    push bx
    call INITOWN
    mov NOTILE, 1
    mov CURP, 0
    mov bx, W
    inc bx
    call SEEDCORNER
    cmp MODE, 2
    jne rb_out
    mov CURP, 1
    mov al, N
    mul WB
    xor bh, bh
    mov bl, N
    add bx, ax
    call SEEDCORNER
rb_out:
    mov NOTILE, 0
    pop bx
    pop ax
    ret
REBUILD ENDP

; ===================== the flood fill (feature 2) ====================
; Player CURP takes color CURC. Every frontier cell of that color is a
; seed. The flood uses the CPU stack: PUSH a cell when it is claimed,
; POP it to look at its 4 neighbours. Claimed cells are marked in own[]
; before they are pushed, so each cell goes on the stack at most once.
ABSORB PROC
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov al, CURP
    mov ah, al
    inc ah
    mov OWNV, ah                ; 1 or 2
    mov PBIT, ah                ; frontier bit 1 or 2
    mov bl, 3
    sub bl, ah
    mov OBIT, bl
    mov bl, 6
    mul bl
    mov PC6, al
    mov al, CURP                ; cnt index of the other player
    xor al, 1
    mov bl, 6
    mul bl
    add al, CURC
    xor ah, ah
    shl ax, 1
    mov OPPCW, ax
    mov bl, CURP
    xor bh, bh
    mov al, CURC
    mov rcol[bx], al
    shl bx, 1
    mov bp, rlbase[bx]          ; BP = end of the region list
    add bp, rlen[bx]
    mov dx, W
    mov ax, 0FFFFh
    push ax                     ; end marker
    mov al, PC6                 ; seeds = this color's frontier list
    add al, CURC
    xor ah, ah
    shl ax, 1
    mov si, ax
    mov cx, bptr[si]
    mov ax, bbase[si]
    mov bptr[si], ax
    mov cnt[si], 0
    sub cx, ax
    shr cx, 1
    mov si, ax
    or cx, cx
    jnz ab_seed
    jmp ab_loop
ab_seed:
    mov di, [si]
    add si, 2
    cmp own[di], 0
    jne ab_sn
    mov al, board[di]
    and al, 7
    cmp al, CURC
    jne ab_sn                   ; recolored by a bomb since
    CLAIM
ab_sn:
    dec cx
    jz ab_loop
    jmp ab_seed
ab_loop:
    pop bx
    cmp bx, 0FFFFh
    jne ab_go
    jmp ab_done
ab_go:
    lea di, [bx-1]
    VISITN
    lea di, [bx+1]
    VISITN
    mov di, bx
    sub di, dx
    VISITN
    mov di, bx
    add di, dx
    VISITN
    jmp ab_loop
ab_done:
    mov bl, CURP
    xor bh, bh
    shl bx, 1
    sub bp, rlbase[bx]
    mov rlen[bx], bp
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
ABSORB ENDP

; Cell DI was just claimed and has a star or bomb on it
TILEHIT PROC
    push ax
    push cx
    mov al, board[di]
    and board[di], 7            ; tile is used up
    cmp NOTILE, 1
    je th_out
    test al, 8
    jz th_bomb
    cmp REAL, 1
    jne th_out
    add MOVESLEFT, 2
    mov STARMSG, 1
    jmp th_out
th_bomb:
    and al, 70h
    mov cl, 4
    shr al, cl
    dec al                      ; bomb number 0..3
    call BOMBAT
    cmp REAL, 1
    jne th_out
    mov BOMBMSG, 1
th_out:
    pop cx
    pop ax
    ret
TILEHIT ENDP

; Bomb AL at cell DI: repaint the free cells of the 3x3 square with
; the colors chosen when the board was made. A new color equal to the
; color being taken is shifted by one, so nothing joins in mid-flood.
BOMBAT PROC
    push ax
    push bx
    push cx
    push dx
    push si
    mov ah, 9
    mul ah
    mov si, ax                  ; SI = index into bombcol
    xor cx, cx                  ; CX = offset index 0,2,..,16
ba_loop:
    mov bx, cx
    mov bx, boff[bx]
    add bx, di                  ; neighbour cell
    cmp own[bx], 0
    jne ba_next
    mov dl, bombcol[si]         ; new color
    cmp dl, CURC
    jne ba_c1
    inc dl
    cmp dl, K
    jb ba_c1
    xor dl, dl
ba_c1:
    mov al, board[bx]
    mov dh, al
    and dh, 7                   ; old color
    and al, 78h
    or al, dl
    mov board[bx], al
    test inb[bx], 1             ; on player 1's frontier? fix the lists
    jz ba_draw
    push si
    push di
    cmp dh, CURC                ; old color is the one being taken: its
    je ba_nodec                 ; count was already reset to 0
    mov al, dh                  ; old color: one cell fewer
    xor ah, ah
    shl ax, 1
    mov si, ax
    dec cnt[si]
ba_nodec:
    mov al, dl                  ; new color: add the cell to its list
    xor ah, ah
    shl ax, 1
    mov si, ax
    inc cnt[si]
    mov ax, bptr[si]
    add bptr[si], 2
    mov di, ax
    mov [di], bx
    pop di
    pop si
ba_draw:
    cmp REAL, 1
    jne ba_next
    push di
    mov di, bx
    call DRAWIDX
    pop di
ba_next:
    inc si
    add cx, 2
    cmp cx, 18
    jb ba_loop
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
BOMBAT ENDP

; ===================== drawing =======================================

; Fill one cell on screen: ES:DI = its top-left corner, AX = word
CELLFILL PROC
    push cx
    push dx
    push di
    mov dl, CELLH
cf_row:
    mov cl, CELLW
    xor ch, ch
    push di
    rep stosw
    pop di
    add di, 160
    dec dl
    jnz cf_row
    pop di
    pop dx
    pop cx
    ret
CELLFILL ENDP

; Draw cell DI (padded index) from board[] and vofs[]
DRAWIDX PROC
    push ax
    push bx
    push di
    push es
    mov bl, board[di]
    xor bh, bh
    shl bx, 1
    mov ax, cellca[bx]
    shl di, 1
    mov di, vofs[di]
    mov bx, 0B800h
    mov es, bx
    call CELLFILL
    pop es
    pop di
    pop bx
    pop ax
    ret
DRAWIDX ENDP

; Repaint player CURP's whole area in color CURC
REDRAWREG PROC
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    push es
    mov bl, CURC
    xor bh, bh
    mov ah, pal[bx]
    mov al, ' '
    mov bp, ax                  ; char + attribute
    mov dl, CURC
    mov bl, CURP
    shl bx, 1
    mov si, rlbase[bx]
    mov cx, rlen[bx]
    shr cx, 1
    mov ax, 0B800h
    mov es, ax
    cmp CELLH, 1
    jne rr_big
rr_loop:                        ; small cells: 2 characters, fast path
    lodsw
    mov bx, ax
    mov board[bx], dl
    shl bx, 1
    mov di, vofs[bx]
    mov es:[di], bp
    mov es:[di+2], bp
    loop rr_loop
    jmp rr_out
rr_big:                         ; big cells: fill CELLH rows of CELLW
    lodsw
    mov bx, ax
    mov board[bx], dl
    shl bx, 1
    mov di, vofs[bx]
    mov ax, bp
    call CELLFILL
    loop rr_big
rr_out:
    pop es
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
REDRAWREG ENDP

; Draw the whole board and fill the video offset table
DRAWBOARD PROC
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push es
    mov ax, 0B800h
    mov es, ax
    mov bx, W
    inc bx
    mov di, BROW0*160 + BCOL0*2
    mov dh, N
dw_row:
    mov dl, N
    push di
dw_col:
    mov si, bx
    shl si, 1
    mov vofs[si], di
    mov al, board[bx]
    xor ah, ah
    mov si, ax
    shl si, 1
    mov ax, cellca[si]
    call CELLFILL
    add di, CELLW2
    inc bx
    dec dl
    jnz dw_col
    pop di
    add di, ROWSTEP
    add bx, 2
    dec dh
    jnz dw_row
    pop es
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
DRAWBOARD ENDP

; ===================== smart hint (feature 6) ========================
; For player CURP: the allowed color with the most frontier cells.
; Out: BESTC (0FFh if no color touches the area)
BESTCOL PROC
    push ax
    push bx
    push cx
    push dx
    mov BESTC, 0FFh
    mov bl, CURP
    xor bh, bh
    mov ch, rcol[bx]            ; own color
    mov al, bl
    mov ah, 6
    mul ah
    shl ax, 1
    mov bx, ax                  ; cnt index of color 0
    xor cl, cl
    xor dx, dx                  ; best count so far
bc_loop:
    cmp cl, K
    jae bc_done
    cmp cl, ch
    je bc_next
    cmp cl, FORBID
    je bc_next
    mov ax, cnt[bx]
    cmp ax, dx
    jbe bc_next
    mov dx, ax
    mov BESTC, cl
bc_next:
    add bx, 2
    inc cl
    jmp bc_loop
bc_done:
    pop dx
    pop cx
    pop bx
    pop ax
    ret
BESTCOL ENDP

; Greedy solver: plays BESTCOL until the board is taken.
; Out: AX = PAR = number of moves. Its move list really wins this
; board, so any move limit >= PAR can be met.
SOLVE PROC
    push bx
    push cx
    push si
    push di
    lea si, board
    lea di, orig
    mov cx, PADW
    rep movsw
    call REBUILD
    mov REAL, 0
    mov CURP, 0
    mov FORBID, 0FFh
    mov PAR, 0
sv_loop:
    mov ax, rlen[0]
    cmp ax, NN2
    jae sv_done
    call BESTCOL
    mov al, BESTC
    cmp al, 0FFh
    je sv_done
    mov CURC, al
    call ABSORB
    PRINTS sDot
    inc PAR
    cmp PAR, 250
    jb sv_loop
sv_done:
    lea si, orig
    lea di, board
    mov cx, PADW
    rep movsw
    mov ax, PAR
    pop di
    pop si
    pop cx
    pop bx
    ret
SOLVE ENDP

; ===================== menu and setup (feature 4) ====================

MENU PROC
    call MOUSE_HIDE
    call CLS
    call CURSOR_OFF
    PRINTAT 3, 25, sTitle
    PRINTAT 6, 28, sMenu1
    PRINTAT 7, 28, sMenu2
    PRINTAT 8, 28, sMenu3
    PRINTAT 9, 28, sMenu4
    PRINTAT 11, 23, sMenuQ
mn_key:
    mov ah, 0
    int 16h
    cmp al, 27
    jne mn_1
    mov al, '4'
mn_1:
    cmp al, '1'
    jb mn_key
    cmp al, '4'
    ja mn_key
    ret
MENU ENDP

SETUP PROC
    push bx
    push cx
    push dx
    call MOUSE_HIDE
    call CLS
    call CURSOR_ON
    cmp MODE, 1
    jne su_t2
    PRINTS sSet1
    jmp su_t
su_t2:
    PRINTS sSet2
su_t:
    mov ANEMPTY, 0
    mov ANMIN, 6
    mov ANMAX, 20
    lea dx, pSize
    call ASKNUM
    mov N, al
    mov ANMIN, 3
    mov ANMAX, 6
    lea dx, pColors
    call ASKNUM
    mov K, al
    mov RQLIMIT, 0
    cmp MODE, 1
    jne su_seed
    mov ANMIN, 0
    mov ANMAX, 250
    lea dx, pLimit
    call ASKNUM
    mov RQLIMIT, ax
su_seed:
    mov ANEMPTY, 1
    mov ANMIN, 0
    mov ANMAX, 0FFFFh
    lea dx, pSeed
    call ASKNUM
    jc su_rand
    mov BOARDSEED, ax
    mov SEEDRAND, 0
    jmp su_calc
su_rand:
    mov SEEDRAND, 1
    mov ah, 2Ch                 ; time: CH hour, CL min, DH sec, DL 1/100
    int 21h
    xor cx, dx
    mov BOARDSEED, cx
su_calc:
    call SETSIZE
    call CURSOR_OFF
    PRINTS sGen
    call BUILDBOARD
    mov LIMMSG, 0
    cmp MODE, 1
    jne su_done
    PRINTS sSolve
    call SOLVE                  ; AX = par
    cmp RQLIMIT, 0
    jne su_user
    add ax, 2                   ; automatic limit = par + 2
    mov MOVESLEFT, ax
    jmp su_done
su_user:
    cmp ax, RQLIMIT
    ja su_low
    mov ax, RQLIMIT
    mov MOVESLEFT, ax
    jmp su_done
su_low:
    mov MOVESLEFT, ax           ; typed limit cannot be met: use par
    mov LIMMSG, 1
su_done:
    pop dx
    pop cx
    pop bx
    ret
SETUP ENDP

; ===================== game screen ===================================

; CURP = player to move, MYC = its color,
; FORBID = opponent's color (2 players) or 0FFh
SETCORNER PROC
    push ax
    push bx
    mov al, TURN
    mov CURP, al
    mov bl, al
    xor bh, bh
    mov al, rcol[bx]
    mov MYC, al
    mov FORBID, 0FFh
    cmp MODE, 2
    jne sc_out
    xor bl, 1
    mov al, rcol[bx]
    mov FORBID, al
sc_out:
    pop bx
    pop ax
    ret
SETCORNER ENDP

; Color buttons are drawn once with BIOS fills. Only the marks change:
; '=' on your color, 'X' on the banned color, '^^^^' under the hint.
DRAWBUTTONS PROC
    push ax
    push bx
    push cx
    push dx
    xor ch, ch                  ; CH = color
db2_btn:
    cmp ch, K
    jae db2_done
    mov al, ch                  ; column = PCOL + 5*color
    mov ah, 5
    mul ah
    add al, PCOL
    mov dl, al
    mov bl, ch
    xor bh, bh
    mov bl, pal[bx]
    push cx
    mov dh, PALROW
    mov al, ' '
    mov cx, 4
    call FILLAT
    inc dh
    call FILLAT
    pop cx
    mov dh, PALROW
    inc dl
    mov al, ch
    add al, '1'
    push cx
    mov cx, 1
    call FILLAT
    pop cx
    inc ch
    jmp db2_btn
db2_done:
    pop dx
    pop cx
    pop bx
    pop ax
    ret
DRAWBUTTONS ENDP

DRAWPALETTE PROC
    push ax
    push cx
    push di
    push es
    mov ax, 0B800h
    mov es, ax
    mov di, (PALROW*80 + PCOL + 2)*2
    xor cl, cl
dp_m:
    cmp cl, K
    jae dp_h
    mov al, ' '
    cmp cl, MYC
    jne dp_m1
    mov al, '='
dp_m1:
    cmp cl, FORBID
    jne dp_m2
    mov al, 'X'
dp_m2:
    mov es:[di], al
    add di, 10
    inc cl
    jmp dp_m
dp_h:
    mov di, (HINTROW*80 + PCOL)*2
    xor cl, cl
dp_hl:
    cmp cl, K
    jae dp_done
    mov ax, 0720h
    cmp cl, HINTC
    jne dp_h1
    mov ax, 0E5Eh               ; yellow '^'
dp_h1:
    mov es:[di], ax
    mov es:[di+2], ax
    mov es:[di+4], ax
    mov es:[di+6], ax
    add di, 10
    inc cl
    jmp dp_hl
dp_done:
    pop es
    pop di
    pop cx
    pop ax
    ret
DRAWPALETTE ENDP

UPDATEPANEL PROC
    push ax
    call SETCORNER
    cmp MODE, 1
    je up_one
    jmp up_two
up_one:
    PRINTAT 4, PCOL, sLeftL
    mov ax, MOVESLEFT
    call PRINTNUM
    PRINTS sPad
    PRINTAT 5, PCOL, sUsedL
    mov ax, MOVESUSED
    call PRINTNUM
    PRINTS sPad
    jmp up_pal
up_two:
    PRINTAT 4, PCOL, sTurnL
    cmp TURN, 0
    jne up_t2
    PRINTS sP1
    jmp up_c
up_t2:
    PRINTS sP2
up_c:
    PRINTAT 5, PCOL, sCellsL
    mov ax, S1
    call PRINTNUM
    PRINTS sSlash
    mov ax, S2
    call PRINTNUM
    PRINTS sPad
up_pal:
    call DRAWPALETTE
    pop ax
    ret
UPDATEPANEL ENDP

DRAWSCREEN PROC
    push ax
    push dx
    push si
    call MOUSE_HIDE
    call CLS
    call CURSOR_OFF
    PRINTAT 0, 2, sTitle
    call DRAWBOARD
    mov ah, 70h                 ; black on grey buttons
    mov dl, PCOL
    mov dh, UNDOROW
    lea si, bUndo
    call VSTR
    mov dh, HINTBROW
    lea si, bHint
    call VSTR
    mov dh, QUITROW
    lea si, bQuit
    call VSTR
    cmp MODE, 1
    jne ds_nl
    PRINTAT 23, PCOL, sLegend
ds_nl:
    PRINTAT 8, PCOL, sPick
    mov dl, K
    add dl, '0'
    mov ah, 02h
    int 21h
    PRINTAT 3, PCOL, sSeedL
    mov ax, BOARDSEED
    call PRINTNUM
    cmp MODE, 1
    jne ds_np
    PRINTAT 6, PCOL, sParL
    mov ax, PAR
    call PRINTNUM
ds_np:
    call DRAWBUTTONS
    call UPDATEPANEL
    call MOUSE_SHOW
    pop si
    pop dx
    pop ax
    ret
DRAWSCREEN ENDP

; S1 / S2 = cells owned by each player
COUNTCELLS PROC
    push ax
    mov ax, rlen[0]
    shr ax, 1
    mov S1, ax
    mov ax, rlen[2]
    shr ax, 1
    mov S2, ax
    pop ax
    ret
COUNTCELLS ENDP

; ===================== mouse + keyboard input ========================

; In: BH = text row, BL = text column. Out: AL = action or 0FFh
HITTEST PROC
    push bx
    push cx
    push dx
    mov al, bh                  ; on the board? pick that cell's color
    sub al, BROW0
    jb ht_nb
    xor ah, ah
    div CELLH                   ; screen row -> board row
    cmp al, N
    jae ht_nb
    mov ch, al                  ; row
    mov al, bl
    sub al, BCOL0
    jb ht_nb
    xor ah, ah
    div CELLW                   ; screen column -> board column
    cmp al, N
    jae ht_nb
    mov cl, al                  ; column
    mov al, ch
    inc al
    mul WB
    add al, cl
    adc ah, 0
    inc ax
    mov bx, ax
    mov al, board[bx]
    and al, 7
    jmp ht_out
ht_nb:
    cmp bh, PALROW              ; color buttons
    jb ht_btn
    cmp bh, PALROW+1
    ja ht_btn
    mov al, bl
    sub al, PCOL
    jb ht_none
    xor ah, ah
    mov cl, 5
    div cl                      ; AL = button, AH = position inside
    cmp ah, 4
    jae ht_none
    cmp al, K
    jae ht_none
    jmp ht_out
ht_btn:
    cmp bl, PCOL
    jb ht_none
    cmp bl, PCOL+12
    ja ht_none
    mov al, 'U'
    cmp bh, UNDOROW
    je ht_out
    mov al, 'H'
    cmp bh, HINTBROW
    je ht_out
    mov al, 'Q'
    cmp bh, QUITROW
    je ht_out
ht_none:
    mov al, 0FFh
ht_out:
    pop dx
    pop cx
    pop bx
    ret
HITTEST ENDP

; Wait for a key or a mouse click.
; Out: AL = color 0..K-1, or 'U', 'H', 'Q'
GETACTION PROC
    push bx
    push cx
    push dx
ga_loop:
    mov ah, 01h
    int 16h
    jz ga_mouse
    mov ah, 0
    int 16h
    cmp al, 27
    jne ga_k0
    mov al, 'Q'
    jmp ga_ret
ga_k0:
    cmp al, 'a'
    jb ga_k1
    cmp al, 'z'
    ja ga_k1
    sub al, 32
ga_k1:
    cmp al, 'U'
    je ga_ret
    cmp al, 'H'
    je ga_ret
    cmp al, 'Q'
    je ga_ret
    cmp al, '1'
    jb ga_mouse
    sub al, '1'
    cmp al, K
    jb ga_ret
ga_mouse:
    mov ax, 3                   ; BX = buttons, CX = x, DX = y (pixels)
    int 33h
    test bx, 1
    jnz ga_down
    mov PREVBTN, 0
    jmp ga_loop
ga_down:
    cmp PREVBTN, 1              ; react once per click
    je ga_loop
    mov PREVBTN, 1
    mov ax, cx
    mov cl, 3
    shr ax, cl                  ; column = x / 8
    shr dx, cl                  ; row = y / 8
    mov bl, al
    mov bh, dl
    call HITTEST
    cmp al, 0FFh
    je ga_loop
ga_ret:
    pop dx
    pop cx
    pop bx
    ret
GETACTION ENDP

; ===================== undo (feature 5) ==============================
; A snapshot is the padded board (colors and tiles in one byte) plus
; the counters. Owners and frontiers are rebuilt from it on undo.

; AL = slot -> AX = address of that snapshot
SNAPADDR PROC
    push bx
    push dx
    xor ah, ah
    mov bx, SNAPSZ
    mul bx
    add ax, offset snaps
    pop dx
    pop bx
    ret
SNAPADDR ENDP

SAVESNAP PROC
    push ax
    push cx
    push si
    push di
    mov al, UNDOTOP
    call SNAPADDR
    mov di, ax
    lea si, board
    mov cx, PADW
    rep movsw
    mov di, ax
    add di, MAXP
    mov ax, MOVESLEFT
    stosw
    mov ax, MOVESUSED
    stosw
    mov al, TURN
    stosb
    mov al, PASSCNT
    stosb
    inc UNDOTOP
    cmp UNDOTOP, NSNAP
    jb ss_1
    mov UNDOTOP, 0
ss_1:
    cmp UNDOCNT, NSNAP
    jae ss_2
    inc UNDOCNT
ss_2:
    pop di
    pop si
    pop cx
    pop ax
    ret
SAVESNAP ENDP

; CF = 1 if there is nothing to undo
RESTSNAP PROC
    cmp UNDOCNT, 0
    jne rs_go
    stc
    ret
rs_go:
    push ax
    push cx
    push si
    push di
    dec UNDOCNT
    cmp UNDOTOP, 0
    jne rs_1
    mov UNDOTOP, NSNAP
rs_1:
    dec UNDOTOP
    mov al, UNDOTOP
    call SNAPADDR
    mov si, ax
    lea di, board
    mov cx, PADW
    rep movsw
    mov si, ax
    add si, MAXP
    lodsw
    mov MOVESLEFT, ax
    lodsw
    mov MOVESUSED, ax
    lodsb
    mov TURN, al
    lodsb
    mov PASSCNT, al
    pop di
    pop si
    pop cx
    pop ax
    clc
    ret
RESTSNAP ENDP

DOUNDO PROC
    push dx
    call RESTSNAP
    jc du_none
    lea dx, mUndoing
    call MSG
    mov HINTC, 0FFh
    call REBUILD
    call MOUSE_HIDE
    call DRAWBOARD
    call MOUSE_SHOW
    lea dx, mUndo
    call MSG
    pop dx
    ret
du_none:
    lea dx, mNoUndo
    call MSG
    pop dx
    ret
DOUNDO ENDP

; ===================== main game loop (features 3, 7) ================

PLAY PROC
    mov MOVESUSED, 0
    mov TURN, 0
    mov PASSCNT, 0
    mov UNDOCNT, 0
    mov UNDOTOP, 0
    mov HINTC, 0FFh
    mov PREVBTN, 0
    call REBUILD
    call COUNTCELLS
    call DRAWSCREEN
    cmp LIMMSG, 1
    jne pl_top
    lea dx, mLimit
    call MSG
pl_top:
    call COUNTCELLS
    call UPDATEPANEL
    cmp MODE, 1
    je pl_one
    jmp pl_two
pl_one:
    mov ax, rlen[0]             ; whole board taken?
    cmp ax, NN2
    jb pl_1b
    jmp pl_win
pl_1b:
    cmp MOVESLEFT, 0
    jne pl_act
    jmp pl_lose
pl_two:
    mov ax, S1
    add ax, S2
    cmp ax, NN
    jb pl_2b
    jmp pl_end2
pl_2b:
    call BESTCOL                ; can this player grow at all?
    cmp BESTC, 0FFh
    jne pl_act
    inc PASSCNT
    cmp PASSCNT, 2
    jb pl_2c
    jmp pl_end2
pl_2c:
    lea dx, mPass
    call MSG
    xor TURN, 1
    jmp pl_top

pl_act:
    call GETACTION
    cmp al, 'Q'
    jne pl_a1
    ret
pl_a1:
    cmp al, 'U'
    jne pl_a2
    call DOUNDO
    jmp pl_top
pl_a2:
    cmp al, 'H'
    jne pl_a3
    call BESTCOL
    mov al, BESTC
    mov HINTC, al
    lea dx, mHint
    cmp al, 0FFh
    jne pl_h1
    lea dx, mNoHint
pl_h1:
    call MSG
    jmp pl_top
pl_a3:
    cmp al, MYC
    jne pl_a4
    lea dx, mSame
    call MSG
    jmp pl_top
pl_a4:
    cmp al, FORBID
    jne pl_a5
    lea dx, mOpp
    call MSG
    jmp pl_top
pl_a5:
    call SAVESNAP
    mov CURC, al
    mov STARMSG, 0
    mov BOMBMSG, 0
    mov REAL, 1
    call MOUSE_HIDE
    call ABSORB
    call REDRAWREG
    call MOUSE_SHOW
    mov REAL, 0
    mov HINTC, 0FFh
    inc MOVESUSED
    lea dx, mNone
    cmp MODE, 1
    jne pl_a6
    dec MOVESLEFT
    cmp STARMSG, 1
    jne pl_a7
    lea dx, mStar
pl_a7:
    cmp BOMBMSG, 1
    jne pl_a8
    lea dx, mBomb
pl_a8:
    call MSG
    jmp pl_top
pl_a6:
    call MSG
    mov PASSCNT, 0
    xor TURN, 1
    jmp pl_top

pl_win:
    lea dx, mWin
    call MSG
    mov ax, MOVESUSED
    call PRINTNUM
    call LBUPDATE
    SETCUR MSGROW+1, PCOL
    PRINTS mKey
    call WAITKEY
    ret
pl_lose:
    lea dx, mLose
    call MSG
    SETCUR MSGROW+1, PCOL
    PRINTS mKey
    call WAITKEY
    ret
pl_end2:
    call COUNTCELLS
    call UPDATEPANEL
    mov ax, S1
    lea dx, mDraw
    cmp ax, S2
    je pl_e3
    lea dx, mP1W
    ja pl_e3
    lea dx, mP2W
pl_e3:
    call MSG
    SETCUR MSGROW+1, PCOL
    PRINTS mKey
    call WAITKEY
    ret
PLAY ENDP

; ===================== leaderboard (feature 10) ======================
; Records are kept sorted by board size, one per size.
LBUPDATE PROC
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    xor bx, bx
    lea si, lb
lu_f:
    cmp bl, LBCNT
    jae lu_ins
    mov al, [si]
    cmp al, N
    jae lu_found
    add si, LBRECSZ
    inc bl
    jmp lu_f
lu_found:
    jne lu_ins                  ; bigger size: insert before it
    mov al, [si+1]              ; same size: better score?
    xor ah, ah
    cmp MOVESUSED, ax
    jb lu_write
    jmp lu_out
lu_ins:
    mov al, LBCNT               ; shift later records down by one
    sub al, bl
    mov cl, LBRECSZ
    mul cl
    mov cx, ax
    jcxz lu_ns
    push si
    mov al, LBCNT
    mov ah, LBRECSZ
    mul ah
    add ax, offset lb
    dec ax
    mov si, ax
    mov di, ax
    add di, LBRECSZ
    std
    rep movsb
    cld
    pop si
lu_ns:
    inc LBCNT
lu_write:
    mov al, N
    mov [si], al
    mov ax, MOVESUSED
    mov [si+1], al
    push si
    SETCUR MSGROW+3, PCOL
    PRINTS mRec
    SETCUR MSGROW+4, PCOL
    call CURSOR_ON
    lea dx, namebuf
    mov ah, 0Ah
    int 21h
    call CURSOR_OFF
    pop si
    mov di, si
    add di, 2
    mov cl, namebuf+1
    xor bx, bx
lu_cp:
    cmp bx, 9
    jae lu_end
    mov al, ' '
    cmp bl, cl
    jae lu_put
    mov al, namebuf[bx+2]
lu_put:
    mov [di+bx], al
    inc bx
    jmp lu_cp
lu_end:
    mov byte ptr [di+9], '$'
lu_out:
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
LBUPDATE ENDP

SHOWLB PROC
    push ax
    push cx
    push dx
    push si
    call CLS
    call CURSOR_OFF
    PRINTS sLBT
    cmp LBCNT, 0
    jne sl_has
    PRINTS sLBE
    jmp sl_end
sl_has:
    xor ch, ch
    mov cl, LBCNT
    lea si, lb
sl_loop:
    PRINTS sLB1
    mov al, [si]
    xor ah, ah
    call PRINTNUM
    PRINTS sLB2
    mov al, [si+1]
    xor ah, ah
    call PRINTNUM
    PRINTS sLB3
    lea dx, [si+2]
    mov ah, 09h
    int 21h
    PRINTS crlf
    add si, LBRECSZ
    loop sl_loop
sl_end:
    PRINTS crlf
    PRINTS mKey
    call WAITKEY
    pop si
    pop dx
    pop cx
    pop ax
    ret
SHOWLB ENDP

end main
