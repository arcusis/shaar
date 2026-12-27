# Profiles and Spaces

Each Profile owns a persistent engine directory. New Spaces default to separate Profiles. Explicitly sharing a Profile also shares its accounts. Switching Spaces retains live tab objects and moves the selected native view. Tabs cannot silently switch to a different profile, and an unknown profile never falls back to the default profile.

Spaces can be renamed, recolored, and removed; removing a shared Space closes its tabs across windows, retains the profile's data, and cannot remove the last Space. The editor and confirmation show the affected window/tab count. Normal tab closure waits for the engine's beforeunload decision. Profile IDs persist before navigation.

Settings creates unused profiles and renames existing profiles without opening windows, changing browser selections, or copying account data. Profiles take an icon and an optional color from the same symbol and theme color pickers as Spaces, and show them wherever the profile appears.

A profile connects at most one account per provider (Google, Microsoft and Apple); the first connected account is its identity, and Add Account offers the providers not yet connected. These edits persist even with no open browser windows. Names are trimmed display metadata; UUIDs identify accounts. New Space can explicitly choose an unused profile or share an existing one. Profile creation has no fixed count limit; persistence tests cover 129 identities.

Related: [[Managed_Workspace_Persistence]], [[Sidebar_Tab_Organization]].
