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

// GeneralsX @feature iOS launcher 06/12/2026 (Ahmed Hasanen)
//
// Native pre-game launcher for iOS, the counterpart of the Android launcher
// (SetupActivity / GeneralsOnlineActivity): game-data check, game text language
// (installed + downloadable community packs), GeneralsOnline sign-in / sign-up,
// credits. Runs inside SDL_main before any engine subsystem starts and returns
// only when the player taps Play with valid game data present, so a fresh
// install without data shows a message instead of crashing in the engine.

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// Blocks (pumping the main run loop) until the player taps Play.
// On return the working directory holds game data and GENERALSX_TEXT_LANGUAGE is set.
void GX_RunIOSLauncher(void);

// Directory holding generalsonline_session.txt on iOS (Library/Application Support).
// Shared with GeneralsOnline_AndroidGlue.cpp so launcher and engine agree.
const char *GX_IOSOnlineStorageDir(void);

// Records fatal signals, uncaught Objective-C exceptions and std::terminate (with a call
// stack) into the already-open diagnostic log (Documents/generals-stderr.log), so a crash on
// a player's device can be diagnosed from the file they can send from the Files app.
void GX_InstallIOSCrashHandler(int logFd);

// Called once per pass of the game loop; when the calls stop for 8 seconds the main thread's
// call stack is written to the log (see IOSLauncher.mm).
void GX_IOSWatchdogTick(void);

// GeneralsX @feature iOS port 08/12/2026 When GX_LOG_STREAM holds "host" or "host:port" (set by the
// launcher's "Send log to PC"), a background thread sends the log file at logPath to that address
// over TCP as it grows, reconnecting when the PC side restarts. Default port 7878.
void GX_StartIOSLogStream(const char *logPath);

#ifdef __cplusplus
}
#endif
