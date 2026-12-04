status: In Progress
assignee: sandbox-bot
branch: eng-42-slugify

# ENG-42 Add a slugify helper

`widgets.text` needs `slugify(s)`: lower-case, ASCII letters and digits kept,
every run of anything else becomes one `-`, no `-` at either end.
`slugify("Hello, World!")` is `hello-world`. Add tests.
