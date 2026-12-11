<!-- SYNC IMPACT REPORT
Version change: 1.0.0 → 1.0.1
Modified principles: I. Specification Language (ASD-STE100) — rewritten in ASD-STE100 style. No semantic change.
Added sections: none (section "Scope of Application" renamed to "Scope" for simpler wording)
Removed sections: none
Deferred items: none — no template placeholders retained
-->

# SDD Software Factory Constitution

## Core Principles

### I. Specification Language (ASD-STE100)

All project text is in English. All writers follow ASD-STE100
(Simplified Technical English).

Rules:

- Write specification files, plan and task documents, code comments,
  documentation, README files, commit messages, and pull request descriptions
  in English.
- Use controlled vocabulary. Use active voice. Use short sentences. Put one
  instruction in one sentence. Use the fewest words possible.
- Keep tool names, identifiers, and file names as keywords. Do not reword
  them.
- Team members can talk in any language. This rule applies to written
  project text only. It does not apply to conversation.

Reason: One controlled language makes project text clear and easy to check
and easy to translate. The language of talk must not go into project text.

## Scope

This rule applies to every person and every agent in this project.

The rule covers:

- All files in `.specify/` (constitution, specs, plans, tasks, checklists)
- Code comments and commit messages
- README files and documentation
- Pull request and issue descriptions

Do not apply the rule to:

- Code names that external interfaces or existing conventions define
- Quoted text from other sources
- Chat and conversation. Chat can use any language.

## Compliance Review

- Check the language in every review of a specification, a plan, a task
  list, or a code change. The text must be English in ASD-STE100 style.
- If text does not obey the rules, reject the change. Or fix the text
  before you approve it.
- Quoted material and keywords are not violations. Flag a word only when a
  writer can reword it.

## Governance

- This constitution has priority over all other project rules and
  conventions.
- To change this constitution:
  1. Write a change proposal.
  2. Increase the version number.
  3. Write a new Sync Impact Report.
  4. Get approval from the project owner.
- Version numbers:
  - MAJOR: You remove a principle. Or you change a principle in a way
    that breaks old rules.
  - MINOR: You add a principle. Or you add large new guidance.
  - PATCH: You add small clarifications or wording fixes.
- Every pull request and review must show that the change obeys this
  constitution. A change that does not obey the principles must have a
  written reason in the change itself.

**Version**: 1.0.1 | **Ratified**: 2026-12-11 | **Last Amended**: 2026-12-11
