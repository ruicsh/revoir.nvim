# Records assets/demo.gif. Run `just demo` from the repository root.
#
# This records the real thing in the author's Neovim config: their theme, their
# keymaps (`<localleader>` is `,`), their sidekick pane, and opencode as the
# agent. It needs that config with revoir, codediff, sidekick and opencode
# installed; it is not a portable sandbox. `demo/run.sh` puts this working tree
# first on the runtimepath, so the recording shows the local code, and loads
# `demo/keycast.lua`, which shows the keys being typed in a corner float.
Output assets/demo.gif
Set Shell bash
Set FontFamily "JetBrainsMono Nerd Font"
Set FontSize 15
Set Columns 168
Set Rows 40
Set TypingSpeed 75ms
Set CursorBlink false
Set Framerate 25
Set PlaybackSpeed 1.6
Set Theme "Catppuccin Mocha"

Hide
Type "bash demo/run.sh"
Enter
Sleep 9s
# Start the agent before recording. Missing this, sidekick has to ask which
# running opencode to use when the comments are sent, and that prompt would
# land in the middle of the take.
Ctrl+\
Sleep 2s
Enter
Sleep 14s
# Hide the pane again until the comments are sent.
Ctrl+w
Ctrl+\
Sleep 1s
Show

Sleep 400ms
Type ":CodeDiff"
Enter
Wait+Screen /Staged Changes/
Sleep 800ms

# Comment on a working-tree line, scroll the code preview, and reference
# another file from the popup.
Enter
Sleep 1200ms
Type "15G"
Sleep 400ms
Type ",a"
Sleep 900ms
# <C-w> puts focus in the read-only preview; ordinary normal-mode scrolling
# works there. Scroll down the file and back to the comment, then <C-w>
# returns to the input at its own cursor.
Ctrl+W
Sleep 900ms
Ctrl+D
Sleep 1200ms
Ctrl+U
Sleep 900ms
Ctrl+W
Sleep 700ms
Type "404s return HTML; see "
Sleep 300ms
Ctrl+F
Wait+Screen /Reference a file/
Sleep 500ms
Type "http"
Sleep 500ms
Enter
Sleep 900ms
Type "for the error shape"
Sleep 300ms
Ctrl+S
Sleep 900ms

# Back to the explorer, into the staged file, comment on a range.
Ctrl+w
Type "h"
Sleep 400ms
Type "/db.ts"
Enter
Sleep 400ms
Enter
Sleep 1200ms
Type "11GV18G"
Sleep 400ms
Type ",a"
Sleep 700ms
Type "retries errors that can never succeed"
Sleep 300ms
Ctrl+S
Sleep 1s

# Ask a question on the backoff line. This config maps no key for it, so type
# the command; :Revoir ask opens the popup in question mode.
Type "6G"
Sleep 400ms
Type ":Revoir ask"
Enter
Wait+Screen /Question/
Sleep 800ms
Type "worth doubling the delay for only 3 attempts?"
Sleep 400ms
Ctrl+S
Sleep 900ms

# Browse the past comments in a fresh popup, then cancel: the history keys
# walk back from the newest and forward again without adding a comment.
Type ",A"
Sleep 700ms
Ctrl+P
Sleep 900ms
Ctrl+P
Sleep 900ms
Ctrl+N
Sleep 900ms
Escape
Sleep 300ms
Escape
Sleep 800ms

# Comment on the whole file as context: <C-a> cycles the kind
# change -> question -> context, so this one is background only.
Type ",A"
Wait+Screen /Comment/
Sleep 700ms
Ctrl+A
Sleep 800ms
Ctrl+A
Wait+Screen /Context/
Sleep 800ms
Type "retries hold a pooled connection"
Sleep 400ms
Ctrl+S
Sleep 900ms

# List every comment so far and jump to the first one.
Type ",l"
Wait+Screen /Comments/
Sleep 1400ms
Enter
Sleep 1200ms

# Open the send preview, untick the staged range comment (it stays stored
# for a later send), and send the rest from the preview. The agent pane
# comes back with the payload in its prompt; match the expanded question
# reference, which only the sent form has.
Type ",S"
Wait+Screen /payload/
Sleep 1000ms
Type "jjj"
Sleep 400ms
Space
Sleep 1200ms
Type "s"
Wait+Screen /\[question\] @src/
Sleep 3s
