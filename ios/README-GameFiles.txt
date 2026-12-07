Generals Zero Hour for iOS - game files
=======================================

This app contains the game ENGINE only. You need your own copy of
Command & Conquer Generals: Zero Hour (Steam or EA app on a PC).
From your PC's Zero Hour install folder
(Steam: Steam\steamapps\common\Command & Conquer Generals - Zero Hour)
copy everything (the *.big files, Data, Maps, Window, ...) in ONE of two ways:

A) Built into the IPA (before installing)
   Put the files into the IPA's folder  Payload/GeneralsXZH.app/GameData/
   (next to this text file), for example with the Windows script
   Add-GameData-To-IPA.ps1, then sideload the new IPA.
   The app uses built-in data whenever GameData holds INIZH.big and WindowZH.big.

B) With the Files app (after installing)
   Files app > On My iPhone/iPad > Generals ZH
   (or Finder on a Mac / iTunes File Sharing on Windows), then tap
   "Check again" in the launcher.

Language: pick it in the launcher (Language > Change language). The game
and the launcher use the same language. Community language packs are built
into the app; official ones come from your own *ZH.big language files.

Developer: Ahmed Hasanen - Telegram @hmdev - ipafire.com (Fire Store)
Logs for bug reports: generals-stderr.log in the Files app folder.
