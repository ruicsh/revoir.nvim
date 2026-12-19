# Records assets/demo.gif. Run `just demo` from the repository root.
#
# This records the real thing in the author's Neovim config: their theme, their
# keymaps (`<localleader>` is `,`), their sidekick pane, and opencode as the
# agent. It needs that config with revoir, codediff, sidekick and opencode
# installed; it is not a portable sandbox. `demo/run.sh` puts this working tree
# first on the runtimepath, so the recording shows the local code.
Output assets/demo.gif
Set Shell bash
Set FontFamily "JetBrainsMono Nerd Font"
Set FontSize 15
Set Columns 168
Set Rows 40
Set TypingSpeed 75ms
Set CursorBlink false
Set Framerate 25
Set PlaybackSpeed 0.6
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

# Send both, and the agent pane comes back with the payload in its prompt.
# Match a phrase short enough not to wrap in the agent pane.
Type ",s"
Wait+Screen /Comments from a code review/
Sleep 3s
