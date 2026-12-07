/*
**	Command & Conquer Generals Zero Hour(tm)
**	Copyright 2025 Electronic Arts Inc.
**
**	This program is free software: you can redistribute it and/or modify
**	it under the terms of the GNU General Public License as published by
**	the Free Software Foundation, either version 3 of the License, or
**	(at your option) any later version.
**
**	This program is distributed in the hope that it will be useful,
**	but WITHOUT ANY WARRANTY; without even the implied warranty of
**	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
**	GNU General Public License for more details.
**
**	You should have received a copy of the GNU General Public License
**	along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// GeneralsX @feature iOS port 07/12/2026 (Ahmed Hasanen) On-screen key bar.
//
// A small keyboard button in the top-right corner of the game opens rows of the keys the game
// uses (Esc, Ctrl/Shift/Alt, 1-0, the command letters, F1-F12, Enter...). Each button sends the
// same SDL key events a hardware keyboard would, so the engine's own hotkey handling does the
// rest. Ctrl, Shift and Alt latch: while lit they are held down, so a touch on the battlefield
// or the next key is taken with that modifier; the next key releases them.

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

struct SDL_Window;

// Adds the key bar above the game's view. Does nothing if the player switched it off in the
// launcher (UserDefaults "gx_show_keybar" = false).
void GX_InstallIOSKeyBar(struct SDL_Window *window);

#ifdef __cplusplus
}
#endif
