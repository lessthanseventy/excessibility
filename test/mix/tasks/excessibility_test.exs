defmodule Mix.Tasks.ExcessibilityTest do
  use ExUnit.Case

  import ExUnit.CaptureIO

  alias Mix.Tasks.Excessibility

  @snapshot_dir Path.join(["test", "excessibility", "html_snapshots"])

  setup do
    # Clean up before and after tests
    File.rm_rf!(@snapshot_dir)
    File.mkdir_p!(@snapshot_dir)

    on_exit(fn ->
      File.rm_rf!(@snapshot_dir)
      Application.delete_env(:excessibility, :axe_runner_path)
      Application.delete_env(:excessibility, :axe_disable_rules)
      Application.delete_env(:excessibility, :cross_snapshot_enabled?)
    end)

    :ok
  end

  describe "no snapshots" do
    test "shows helpful message when no snapshots exist" do
      output =
        capture_io(fn ->
          catch_exit(Excessibility.run([]))
        end)

      assert output =~ "No snapshots found"
      assert output =~ "mix test"
    end
  end

  describe "file filtering" do
    setup :setup_passing_mock

    test "excludes .good.html and .bad.html files" do
      # Create test files
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")
      File.write!(Path.join(@snapshot_dir, "test.good.html"), "<html></html>")
      File.write!(Path.join(@snapshot_dir, "test.bad.html"), "<html></html>")
      File.write!(Path.join(@snapshot_dir, "another.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run([])
        end)

      # Should report checking 2 snapshots (test.html and another.html)
      assert output =~ "Checking 2 snapshot(s)"
      assert output =~ "passed accessibility checks"
    end

    test "handles empty snapshot directory" do
      output =
        capture_io(fn ->
          catch_exit(Excessibility.run([]))
        end)

      # Should show helpful message about no snapshots
      assert output =~ "No snapshots found"
    end
  end

  describe "axe-core violations" do
    setup :setup_failing_mock

    test "reports violations with impact level and help URL" do
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          catch_exit(Excessibility.run([]))
        end)

      assert output =~ "### Issues Found"
      assert output =~ "**test.html**"
      assert output =~ "[CRITICAL]"
      assert output =~ "image-alt"
      assert output =~ "Images must have alternative text"
      assert output =~ "https://dequeuniversity.com/rules/axe/4.11/image-alt"
      assert output =~ "2 element(s) affected"
    end

    test "exits with shutdown 1 when violations found" do
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      capture_io(fn ->
        assert catch_exit(Excessibility.run([])) == {:shutdown, 1}
      end)
    end

    test "shows count of files with issues vs passed" do
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          catch_exit(Excessibility.run([]))
        end)

      assert output =~ "1 file(s) with issues, 0 passed"
    end
  end

  describe "axe-core runner error" do
    setup :setup_error_mock

    test "reports error when axe-runner fails" do
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          catch_exit(Excessibility.run([]))
        end)

      assert output =~ "### Issues Found"
      assert output =~ "Error:"
    end
  end

  describe "disable rules config" do
    setup :setup_passing_mock

    test "runs successfully with axe_disable_rules configured" do
      Application.put_env(:excessibility, :axe_disable_rules, ["color-contrast", "image-alt"])
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run([])
        end)

      assert output =~ "passed accessibility checks"
    end

    test "runs successfully without axe_disable_rules configured" do
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run([])
        end)

      assert output =~ "passed accessibility checks"
    end
  end

  describe "cross-snapshot diffing" do
    setup :setup_passing_mock

    # A filter interaction that drops a table row — content changes with no
    # aria-live, which only a before/after comparison can catch.
    @table_two ~s(<table><tbody><tr><td>Request A</td></tr><tr><td>Request B</td></tr></tbody></table>)
    @table_one ~s(<table><tbody><tr><td>Request A</td></tr></tbody></table>)

    test "flags content changed without aria-live across snapshots of one test" do
      write_capture("page_test_1_initial.html", "page test", 1, @table_two)
      write_capture("page_test_2_filter.html", "page test", 2, @table_one)

      output =
        capture_io(fn ->
          assert catch_exit(Excessibility.run([])) == {:shutdown, 1}
        end)

      assert output =~ "### Issues Found"
      assert output =~ "content_change_without_live_region"
      assert output =~ "aria-live"
    end

    test "passes when the changed content is inside a live region" do
      write_capture("p_1.html", "page test", 1, ~s(<div role="status">#{@table_two}</div>))
      write_capture("p_2.html", "page test", 2, ~s(<div role="status">#{@table_one}</div>))

      output = capture_io(fn -> Excessibility.run([]) end)

      assert output =~ "passed accessibility checks"
    end

    test "does not run on snapshots without capture metadata" do
      File.write!(Path.join(@snapshot_dir, "Mod_10.html"), "<html><body>#{@table_two}</body></html>")
      File.write!(Path.join(@snapshot_dir, "Mod_20.html"), "<html><body>#{@table_one}</body></html>")

      output = capture_io(fn -> Excessibility.run([]) end)

      assert output =~ "passed accessibility checks"
    end

    test "respects :cross_snapshot_enabled? = false" do
      Application.put_env(:excessibility, :cross_snapshot_enabled?, false)
      write_capture("page_test_1.html", "page test", 1, @table_two)
      write_capture("page_test_2.html", "page test", 2, @table_one)

      output = capture_io(fn -> Excessibility.run([]) end)

      assert output =~ "passed accessibility checks"
    end
  end

  describe "multiple viewports" do
    setup do
      on_exit(fn -> Application.delete_env(:excessibility, :viewports) end)
      :ok
    end

    test "--viewports flag reaches the runner and clean results pass" do
      setup_multi_viewport_mock(clean?: true)
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run(["--viewports", "1440x900,320x800"])
        end)

      assert output =~ "passed accessibility checks"
    end

    test "per-viewport violations are attributed to their width" do
      setup_multi_viewport_mock(clean?: false)
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          assert catch_exit(Excessibility.run(["--viewports", "1440x900,320x800"])) ==
                   {:shutdown, 1}
        end)

      assert output =~ "### Issues Found"
      assert output =~ "@320x800"
      assert output =~ "image-alt"
      refute output =~ "@1440x900"
    end

    test ":viewports config is honored without a CLI flag" do
      setup_multi_viewport_mock(clean?: true)
      Application.put_env(:excessibility, :viewports, [{1440, 900}, {320, 800}])
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run([])
        end)

      assert output =~ "passed accessibility checks"
    end
  end

  describe "own-flag argument stripping" do
    setup do
      on_exit(fn -> Application.delete_env(:excessibility, :viewports) end)
      :ok
    end

    test "a bare --viewports does not swallow the --check-clipping that follows it" do
      setup_clipping_mock(clipped?: false)
      Application.put_env(:excessibility, :viewports, [{1440, 900}, {320, 800}])
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      # The clipping mock exits 1 unless it receives --check-clipping.
      output = capture_io(fn -> Excessibility.run(["--viewports", "--check-clipping"]) end)

      assert output =~ "passed accessibility checks"
    end

    test "an unparseable --viewports= value is reported rather than silently ignored" do
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      assert_raise Mix.Error, ~r/Invalid --viewports: 1440X900/, fn ->
        Excessibility.run(["--viewports=1440X900"])
      end
    end
  end

  describe "clipping detection" do
    setup do
      on_exit(fn -> Application.delete_env(:excessibility, :check_clipping) end)
      :ok
    end

    test "--check-clipping failures are attributed to their viewport" do
      setup_clipping_mock(clipped?: true)
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          assert catch_exit(Excessibility.run(["--viewports", "1440x900,320x800", "--check-clipping"])) ==
                   {:shutdown, 1}
        end)

      assert output =~ "### Issues Found"
      assert output =~ "@320x800"
      assert output =~ "button#ship"
      assert output =~ "18px of 300px visible"
      assert output =~ "horizontal overflow"
    end

    test "clean clipping results pass" do
      setup_clipping_mock(clipped?: false)
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          Excessibility.run(["--viewports", "1440x900,320x800", "--check-clipping"])
        end)

      assert output =~ "passed accessibility checks"
    end

    test ":check_clipping config works without the flag" do
      setup_clipping_mock(clipped?: true)
      Application.put_env(:excessibility, :check_clipping, true)
      File.write!(Path.join(@snapshot_dir, "test.html"), "<html></html>")

      output =
        capture_io(fn ->
          assert catch_exit(Excessibility.run(["--viewports", "1440x900,320x800"])) ==
                   {:shutdown, 1}
        end)

      assert output =~ "button#ship"
    end
  end

  describe "screenshots" do
    setup do
      on_exit(fn -> Application.delete_env(:excessibility, :screenshots) end)
      :ok
    end

    test "--screenshots writes a PNG next to each snapshot" do
      setup_screenshot_mock()
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      capture_io(fn -> Excessibility.run(["--screenshots"]) end)

      assert File.exists?(Path.join(@snapshot_dir, "landing.png"))
    end

    test ":screenshots config is honored without a CLI flag" do
      setup_screenshot_mock()
      Application.put_env(:excessibility, :screenshots, true)
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      capture_io(fn -> Excessibility.run([]) end)

      assert File.exists?(Path.join(@snapshot_dir, "landing.png"))
    end

    test "--screenshots is off by default" do
      setup_no_screenshot_mock()
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      output = capture_io(fn -> Excessibility.run([]) end)

      assert output =~ "passed accessibility checks"
      refute File.exists?(Path.join(@snapshot_dir, "landing.png"))
    end

    test "a bare --viewports does not swallow the --screenshots that follows it" do
      setup_screenshot_mock()
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      # The mock exits 1 unless it receives --screenshot, so a swallowed flag
      # fails here rather than merely producing no image.
      capture_io(fn -> Excessibility.run(["--viewports", "--screenshots"]) end)

      assert File.exists?(Path.join(@snapshot_dir, "landing.png"))
    end

    test "--screenshots with --viewports writes one PNG per width" do
      setup_screenshot_mock()
      File.write!(Path.join(@snapshot_dir, "landing.html"), "<html></html>")

      capture_io(fn -> Excessibility.run(["--screenshots", "--viewports", "1440x900,320x800"]) end)

      assert File.exists?(Path.join(@snapshot_dir, "landing.1440x900.png"))
      assert File.exists?(Path.join(@snapshot_dir, "landing.320x800.png"))
      refute File.exists?(Path.join(@snapshot_dir, "landing.png"))
    end
  end

  # --- Mock Helpers ---

  # Writes the PNG(s) the real runner would write, but only when it actually
  # received --screenshot — otherwise errors, so these tests prove the flag is
  # plumbed through. Mirrors the runner's per-viewport suffixing.
  defp setup_screenshot_mock do
    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      const fs = require("fs");
      const args = process.argv.slice(2);
      const idx = args.indexOf("--screenshot");
      if (idx === -1 || !args[idx + 1]) {
        process.stdout.write(JSON.stringify({error: "playwright_error", message: "runner did not receive --screenshot"}));
        process.exit(1);
      }
      const base = args[idx + 1];
      const vIdx = args.indexOf("--viewports");
      if (vIdx === -1) {
        fs.writeFileSync(base, "png");
        process.stdout.write(JSON.stringify({violations: [], passes: [], incomplete: []}));
      } else {
        const vps = args[vIdx + 1].split(",");
        for (const vp of vps) fs.writeFileSync(base.replace(/\\.png$/, `.${vp}.png`), "png");
        process.stdout.write(JSON.stringify({
          results: vps.map((vp) => ({viewport: vp, violations: [], incomplete: [], passes_count: 1, inapplicable_count: 0}))
        }));
      }
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  # Errors if --screenshot is passed, so the default-off case is proven rather
  # than merely observed as a missing file.
  defp setup_no_screenshot_mock do
    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      if (process.argv.slice(2).includes("--screenshot")) {
        process.stdout.write(JSON.stringify({error: "playwright_error", message: "runner unexpectedly received --screenshot"}));
        process.exit(1);
      }
      process.stdout.write(JSON.stringify({violations: [], passes: [], incomplete: []}));
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  # Emits per-viewport results with clipping data, but only when the
  # runner actually received --check-clipping.
  defp setup_clipping_mock(clipped?: clipped?) do
    narrow_clipping =
      if clipped? do
        ~s({page_overflow: true, clipped: [{selector: "button#ship", width: 300, visible: 18, ratio: 0.06, html: "<button id='ship'>"}]})
      else
        "{page_overflow: false, clipped: []}"
      end

    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      const args = process.argv.slice(2);
      if (!args.includes("--check-clipping")) {
        process.stdout.write(JSON.stringify({error: "playwright_error", message: "runner did not receive --check-clipping"}));
        process.exit(1);
      }
      process.stdout.write(JSON.stringify({
        results: [
          {viewport: "1440x900", violations: [], incomplete: [], passes_count: 1, inapplicable_count: 0, clipping: {page_overflow: false, clipped: []}},
          {viewport: "320x800", violations: [], incomplete: [], passes_count: 1, inapplicable_count: 0, clipping: #{narrow_clipping}}
        ]
      }));
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  # Emits per-viewport results, but only when the runner actually received
  # --viewports 1440x900,320x800 — otherwise errors, so these tests prove
  # the flag is plumbed through.
  defp setup_multi_viewport_mock(clean?: clean?) do
    narrow_violations =
      if clean? do
        "[]"
      else
        """
        [{
          id: "image-alt",
          impact: "critical",
          description: "Images must have alternative text",
          helpUrl: "https://dequeuniversity.com/rules/axe/4.11/image-alt",
          nodes: [{html: "<img src='a.png'>"}]
        }]
        """
      end

    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      const args = process.argv.slice(2);
      const idx = args.indexOf("--viewports");
      if (idx === -1 || args[idx + 1] !== "1440x900,320x800") {
        process.stdout.write(JSON.stringify({error: "playwright_error", message: "runner did not receive --viewports"}));
        process.exit(1);
      }
      process.stdout.write(JSON.stringify({
        results: [
          {viewport: "1440x900", violations: [], incomplete: [], passes_count: 1, inapplicable_count: 0},
          {viewport: "320x800", violations: #{String.trim(narrow_violations)}, incomplete: [], passes_count: 1, inapplicable_count: 0}
        ]
      }));
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  defp write_capture(name, test, sequence, body) do
    content =
      "<!--\nExcessibility Snapshot\nTest: #{test}\nSequence: #{sequence}\n-->\n" <>
        "<html><body>#{body}</body></html>"

    File.write!(Path.join(@snapshot_dir, name), content)
  end

  describe "--dir" do
    setup do
      dir = Path.join(System.tmp_dir!(), "a11y_dir_#{:erlang.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(dir, "findings"))
      File.write!(Path.join(dir, "index.html"), "<html></html>")
      File.write!(Path.join(dir, "findings/one.html"), "<html></html>")
      File.write!(Path.join(dir, "findings/one.bad.html"), "<html></html>")
      out = Path.join(dir, "out")
      log = Path.join(dir, "argv.log")

      mock_path =
        create_mock_script("""
        #!/usr/bin/env node
        const fs = require("fs");
        const argv = process.argv.slice(2);
        fs.appendFileSync(#{inspect(log)}, JSON.stringify(argv) + "\\n");
        const bad = argv[0].endsWith("one.html") && argv.includes("data-palette=dark");
        const violations = bad
          ? [{id: "color-contrast", impact: "serious", description: "d", helpUrl: "", nodes: [{}, {}]}]
          : [];
        process.stdout.write(JSON.stringify({violations, passes: [], incomplete: []}));
        """)

      Application.put_env(:excessibility, :axe_runner_path, mock_path)
      on_exit(fn -> File.rm_rf!(dir) end)

      %{dir: dir, out: out, log: log}
    end

    test "scans pages in place once per palette without touching the snapshot folder", %{dir: dir, out: out, log: log} do
      output =
        capture_io(fn ->
          Excessibility.run(["--dir", dir, "--palettes", "data-palette=light,sepia", "--out", out])
        end)

      assert output =~ "Checking 2 page(s)"
      assert output =~ "All 4 snapshot(s) passed"
      assert File.ls!(@snapshot_dir) == []

      calls = log |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
      assert length(calls) == 4
      assert Enum.all?(calls, fn [url | _] -> String.starts_with?(url, "file://" <> dir) end)
      assert Enum.count(calls, &(["--html-attr", "data-palette=sepia"] -- &1 == [])) == 2

      %{"pages" => pages} = out |> Path.join("results.json") |> File.read!() |> Jason.decode!()

      assert Enum.map(pages, & &1["page"]) ==
               ["findings/one.html [light]", "findings/one.html [sepia]", "index.html [light]", "index.html [sepia]"]

      assert Enum.all?(pages, & &1["passed"])
    end

    test "exits non-zero and records the violation when a palette fails", %{dir: dir, out: out} do
      output =
        capture_io(fn ->
          assert catch_exit(Excessibility.run(["--dir", dir, "--palettes", "data-palette=light,dark", "--out", out])) ==
                   {:shutdown, 1}
        end)

      assert output =~ "findings/one.html [dark]"
      assert output =~ "color-contrast"

      %{"pages" => pages} = out |> Path.join("results.json") |> File.read!() |> Jason.decode!()
      failed = Enum.find(pages, &(not &1["passed"]))

      assert failed["page"] == "findings/one.html [dark]"
      assert [%{"rule" => "color-contrast", "impact" => "serious", "elements" => 2}] = failed["violations"]
    end

    test "puts screenshots in --out, one per page and palette", %{dir: dir, out: out, log: log} do
      capture_io(fn ->
        Excessibility.run(["--dir", dir, "--palettes", "data-palette=light", "--screenshots", "--out", out])
      end)

      shots =
        log
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.map(&Jason.decode!/1)
        |> Enum.map(fn argv -> argv |> Enum.drop_while(&(&1 != "--screenshot")) |> Enum.at(1) end)
        |> Enum.sort()

      assert shots == [Path.join(out, "findings--one--light.png"), Path.join(out, "index--light.png")]
    end

    test "fails on a directory with no pages", %{out: out} do
      empty = Path.join(out, "empty")
      File.mkdir_p!(empty)
      assert_raise Mix.Error, ~r/No HTML files found/, fn -> Excessibility.run(["--dir", empty]) end
    end

    test "refuses test arguments, and a malformed --palettes", %{dir: dir} do
      assert_raise Mix.Error, ~r/cannot run tests/, fn -> Excessibility.run(["--dir", dir, "test/foo_test.exs"]) end

      assert_raise Mix.Error, ~r/Invalid --palettes/, fn ->
        Excessibility.run(["--dir", dir, "--palettes", "light,dark"])
      end

      assert_raise Mix.Error, ~r/Invalid --palettes/, fn ->
        Excessibility.run(["--dir", dir, "--palettes", "data-palette=,"])
      end
    end
  end

  defp setup_passing_mock(_context) do
    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      const result = JSON.stringify({violations: [], passes: [{id: "test"}], incomplete: []});
      process.stdout.write(result);
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  defp setup_failing_mock(_context) do
    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      const result = JSON.stringify({
        violations: [
          {
            id: "image-alt",
            impact: "critical",
            description: "Images must have alternative text",
            helpUrl: "https://dequeuniversity.com/rules/axe/4.11/image-alt",
            nodes: [{html: "<img src='a.png'>"}, {html: "<img src='b.png'>"}]
          }
        ],
        passes: [],
        incomplete: []
      });
      process.stdout.write(result);
      process.exit(0);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  defp setup_error_mock(_context) do
    mock_path =
      create_mock_script("""
      #!/usr/bin/env node
      process.stderr.write("Something went wrong");
      process.exit(1);
      """)

    Application.put_env(:excessibility, :axe_runner_path, mock_path)

    on_exit(fn -> File.rm_rf!(Path.dirname(mock_path)) end)
    :ok
  end

  defp create_mock_script(content) do
    dir = Path.join(System.tmp_dir!(), "mock_axe_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "axe-runner.js")
    File.write!(path, content)
    File.chmod!(path, 0o755)
    path
  end
end
