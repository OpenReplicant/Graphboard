# Graphboard

What Substrate runs Cognee with, and Cognee does not have: one extractor and the server that puts it in place. Python,
because Cognee is Python. Read `README.md`.

- Test: `./test.sh`, offline.
- It reaches into Cognee at one place, `extract_content_graph` (`extractor.install`), which fails loudly if Cognee moves it. Check it when
  Substrate moves its Cognee pin.
- Use what Cognee has before adding anything here. What was here before is at the tag `archive/boards-1`.
- Changes go by pull request.
