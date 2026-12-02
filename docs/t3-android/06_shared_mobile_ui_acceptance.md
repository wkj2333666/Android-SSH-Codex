# Shared mobile UI, distinct agents

Codex Android is the reference for navigation, project browsing, message
layout and composing. T3 uses the same presentation where the interactions
mean the same thing. It does not use the Codex transport or invent operations
its server does not support.

## Acceptance journeys

1. Open each app at the same phone size and in the same theme. Move from
   Hosts to the workspace and back. Compare the heading, section switcher,
   project selector, search and keyboard behavior. Common actions use the same
   position; an unsupported action isn't rendered as a dummy button. T3's
   web UI remains reachable.
2. Start a T3 thread. Before creating it, the user can tell which agent
   instance and model will receive the message. Select another available
   agent; the offered models/options belong to it. Creating the thread
   passes that instance ID, model and options, not a display label.
3. Open an existing thread. The settings entry is beside the composer and
   shows that thread's agent and model. Cancel a change: the draft, thread
   settings and remote state stay unchanged. Apply a change: preserve the
   existing T3 command semantics; show rejection, not a false success.
   Codex-only users do not need to choose a second agent. No implicit switch
   to Codex if an agent disappears.
4. Read an exchange containing adjacent tool/reasoning events. It starts
   compact; expanding it preserves each detail without occupying the whole
   screen. A question, approval or error remains visible outside the collapsed
   group. The reply and its copy action remain accessible.

## Evidence

Record widget/command test results separately from observations of the built
Android UI. Compare both apps under the same display configuration. Verify the
connected picker journey, not just an empty workspace. If a live connection or
candidate APK was unavailable, explicitly mark that journey unverified.
