"""The guide: an AI character that reads and changes a person's Spine.

He holds at most one thing in his hands (posts, a title, a grid of titles, a list, a
choice or suggestions), says one short line, and saves nothing until the person taps the
green check. The pieces:

- scene: builds what he holds, from the database, in the shapes the app already draws.
- proposals: runs a change for real inside a transaction that is rolled back (the dry
  run), keeps the calls, and runs them for real when the check comes (all of them or
  none).
- toolset: the tools the model sees, and what their results are remembered as.
- engine: one turn, from the person's message to the end of his answer, as events.
- opening: the page the tab opens on, made from data with no model call.
"""
