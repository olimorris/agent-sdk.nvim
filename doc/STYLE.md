# Docs style guide

How to write `README.md` and the docs site's pages. The base is the [Microsoft Writing Style Guide](https://learn.microsoft.com/en-us/style-guide/welcome/), and this page holds only what AgentSDK adds or changes. `doc/GLOSSARY.md` sets the words for each concept.

`make lint_docs` checks spelling, sentence length, and some of the glossary's terms. It can't check the rest of this page, so read it before you write.

## Know who you're writing for

"You" is the page's reader, and each docs section has one:

| Section | "You" is |
| --- | --- |
| Get started, Walkthroughs, Build a plugin, Reference | The plugin author. Call the other person "the user" |
| Configure | The user. Call the plugin "a plugin" or "the plugin" |
| Write an adapter | Whoever writes the adapter |

When a Configure page has something for plugin authors, put it last, under a "For plugin authors" heading. There, "you" is the plugin author.

## Open with what the reader can do

The first sentence says what the page lets the reader do, or what the thing does for them. Background comes after it.

- **Write:** "Parameters set the model, how hard it thinks, and anything else an adapter sends."
- **Not:** "An adapter connects AgentSDK to a model or agent."

A walkthrough opens with what it builds and how many lines it takes.

## Name pages and headings

- A task starts with a verb: "Send a prompt", not "Sending a prompt"
- Reference material is a noun: "Built-in adapters", "Options"
- Use the plain word a reader would scan for, in as few words as possible: "Security", not "Kept out of sight"
- A heading makes sense without the page around it: "Change the log level", not "Turning it up"
- A page's `title` follows the same rules. Its `sidebarTitle` can be shorter, like "Logging"
- Headings use sentence case

When you rename a heading, its anchor changes. Search the repo for the old one and update every link.

## Give each kind of page the same shape

**A walkthrough:** what it builds, what the user sees, "Build the plugin", "The whole plugin", "Try it", "What's left out", "Next steps".

**A Configure page:**

1. What it lets the user do
2. The smallest config that works, ready to copy
3. Options and tasks, most common first
4. "Troubleshooting", if things go wrong often enough to need it
5. "For plugin authors", if there's anything to say to them

**A Reference page:** what it covers, a short example, then every field, option, or method in tables.

"Troubleshooting" is the only name for that section. Give it a table of errors and fixes, or a list of things to check.

## Write sentences

- Cut any word that doesn't change the meaning
- Put one idea in each sentence. Split one that strings three clauses together
- Use the present tense and the active voice: "The SDK reads the key", not "The key is read"
- Say what a feature does, and leave out "powerful", "seamless", and "simply"
- Use the precise term over a casual paraphrase
- When you reword something, check the new version is still true

## Punctuate and format

- Put a comma before the last "and" or "or" in a list of three or more: "text, reasoning, and tool calls"
- Use a plain dash "-", never an em dash
- Leave the full stop off the end of a list item or table cell. Keep the ones between its sentences
- Put code, file names, option names, and values in backticks
- Link to another page as "See [Credentials](/configure/credentials)", with the page's sidebar title or the section's subject as the text
