# color-flood-emu8086
Color Flood puzzle game in 8086 assembly (EMU8086) 
# Color Flood (EMU8086)

Color Flood puzzle game written in 8086 assembly, made for EMU8086.
It runs in 80x25 text mode and supports both mouse and keyboard.

## How to run

1. Open **EMU8086**.
2. Open `colorflood.asm`.
3. Click **Emulate**, then **Run**.
4. The game runs in the emulator screen window. EMU8086 is slow, so wait while dots appear during board setup.

## How to play

- You start from the **top-left corner**.
- Pick a color (click a color button, click a board cell, or press `1`–`6`). Your area changes to that color and absorbs touching cells of the same color.
- Make the whole board one color before your moves run out to win.

| Key | Action |
|-----|--------|
| `1`–`6` | Pick a color |
| `U` | Undo (up to 5 moves) |
| `H` | Hint (best color, no move used) |
| `Q` / `ESC` | Quit to menu |

## Features

1. **Random Board** – random N×N board (6–20) with 3–6 colors
2. **Flood Fill** – your area grows by absorbing same-colored neighbours
3. **Win / Lose** – move limit based on the computer's solution (Par)
4. **Custom Setup** – choose board size, number of colors, move limit and seed
5. **Undo** – take back up to 5 moves
6. **Smart Hint** – marks the color that grows your area the most
7. **Two-Player Mode** – players start from opposite corners and take turns
8. **Bonus Tiles** – `*` star gives +2 moves, `@` bomb recolors nearby cells
9. **Seed Replay** – the same seed always gives the same board
10. **Leaderboard** – best (fewest moves) result for each board size

## Files

- `colorflood.asm` – full source code
- `Color Flood Features.pdf` – feature description
