# UML diagrams

The diagrams are written in [Mermaid](https://mermaid.js.org). Each `.mmd` file is the source; the `.png` next to it
is the rendered picture. The LaTeX report uses PDF versions of the same files (`paper/report/figures/` in the main
workspace).

| File | Kind | Shows |
|---|---|---|
| `class_contracts.mmd` | UML class diagram | `TapStreams`, `AdvancePool`, `OpenTapERC20`, `MockUSD`, the interfaces (lollipops) and structs |
| `class_tests.mmd` | UML class diagram | the Remix test kit: `OpenTapWorld`, `TestClock`, the two harnesses, `Actor` and the 5 test contracts |
| `state_stream.mmd` | UML state machine | one stream: Active → Ended / Cancelled → Settled |
| `state_advance.mmd` | UML state machine | one advance: None → Active → None or Defaulted (final) |
| `activity_s1_happy_path.mmd` | UML activity diagram | `tests/Scenario1_HappyPath_test.sol` |
| `activity_s2_default.mmd` | UML activity diagram | `tests/Scenario2_Default_test.sol` |
| `activity_s3_credit_ladder.mmd` | UML activity diagram | `tests/Scenario3_CreditLadder_test.sol` |
| `activity_edge_deadline.mmd` | UML activity diagram | `tests/EdgeCase_ScheduleDeadline_test.sol` |

How to read the activity diagrams:
- Mermaid has no swimlanes, so the colour and the bold name show who acts:
  - blue = lender;
  - green = fans;
  - orange = creator;
  - grey = anyone;
  - purple = our contracts;
  - red = a revert.
- Small diamonds are UML decisions, with `[guards]` on the arrows.
- Only the branches that the test takes are drawn.
- Times are seconds after the fans subscribe.

## Edit and re-render
- Quick view: paste a `.mmd` file into <https://mermaid.live>.
- Command line, with the same look:
  ```bash
  npx -p @mermaid-js/mermaid-cli mmdc -i activity_s1_happy_path.mmd -o activity_s1_happy_path.png -c mermaid.config.json -s 2
  ```
  Use `-o name.pdf` for a vector PDF.
- The activity diagrams use the shapes `f-circ` (start) and `fr-circ` (end). They need Mermaid 11.3 or newer.

## Preview
![Contracts](class_contracts.png)
![Scenario 1](activity_s1_happy_path.png)
![Scenario 2](activity_s2_default.png)
![Scenario 3](activity_s3_credit_ladder.png)
![Edge case](activity_edge_deadline.png)
![Advance states](state_advance.png)
![Stream states](state_stream.png)
![Test kit](class_tests.png)
