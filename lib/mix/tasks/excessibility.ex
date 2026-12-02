defmodule Mix.Tasks.Excessibility do
  @shortdoc "Run accessibility checks on snapshots"

  @moduledoc """
  Runs axe-core accessibility checks on HTML snapshots.

  ## Usage

  With no arguments, checks ALL existing snapshots:

      mix excessibility

  With arguments, runs tests first then checks NEW snapshots only:

      # Run a test file
      mix excessibility test/my_app_web/live/page_live_test.exs

      # Run a specific test by line number
      mix excessibility test/my_app_web/live/page_live_test.exs:42

      # Run tests with a tag
      mix excessibility --only a11y

      # Run a describe block
      mix excessibility test/my_test.exs:10

      # Scan each snapshot at several widths (WCAG 1.4.10 Reflow only
      # shows up at narrow viewports)
      mix excessibility --viewports 1440x900,320x800

      # Also flag interactive elements that are mostly outside the
      # visible area, and page-level horizontal overflow
      mix excessibility --viewports 1440x900,320x800 --check-clipping

      # Also save a full-page PNG next to each snapshot (one per viewport
      # when --viewports is given). Off by default: it drives a browser
      # screenshot per snapshot per width
      mix excessibility --screenshots --viewports 1440x900,320x800

  Scan a built directory of HTML in place, no copy into the snapshot folder,
  once per palette, and write the evidence where you say. It exits non-zero on
  any violation, so it can gate a build:

      mix excessibility --dir _site --palettes data-palette=light,dark,contrast,sepia \\
        --viewports 1280x800,390x800 --screenshots --out _a11y

  `--dir DIR` scans every `*.html` under DIR (recursively; `.good.html` and
  `.bad.html` are skipped) over `file://`, and fails when DIR has none.
  `--palettes ATTR=v1,v2,...` scans each page once per value, with ATTR set on
  `<html>` after load. `--out DIR` receives the screenshots and `results.json`
  (per page and palette: pass or fail, each violation's rule, impact, viewport
  and element count, and any rule findings); without it screenshots sit beside
  each page. Each page/palette/viewport costs one axe run, so a gate run grows
  with all three.

  ## Configuration

  - `:axe_disable_rules` - List of axe rule IDs to disable (default: `[]`)
  - `:viewports` - List of `{width, height}` tuples to scan each snapshot
    at (default: single 1280x720 scan). Equivalent to the `--viewports`
    flag; the flag wins when both are given.
  - `:screenshots` - Save a full-page PNG beside each snapshot, one per
    viewport (default: `false`). Equivalent to the `--screenshots` flag.
  - `:check_clipping` - Flag interactive elements whose visible width falls
    below `:clipping_ratio`, plus page-level horizontal overflow (default:
    `false`). Equivalent to the `--check-clipping` flag.
  - `:clipping_ratio` - Minimum visible-width ratio before an element counts
    as clipped (default: `0.9`)
  - `:excessibility_output_path` - Base directory for snapshots (default: `"test/excessibility"`)
  - `:cross_snapshot_enabled?` - Diff consecutive snapshots of the same test
    to flag content that changed without an `aria-live` region (default:
    `true`). Only fires on snapshots that carry capture metadata.

  ## Prerequisites

  Run `mix excessibility.install` first to install axe-core and Playwright via npm.
  """

  use Mix.Task

  import Excessibility.Paths

  @requirements ["app.config"]

  @impl Mix.Task
  def run(args) do
    {viewports, args} = extract_viewports(args)
    {check_clipping?, args} = extract_check_clipping(args)
    {dir, args} = extract_value(args, "--dir")
    {palettes, args} = extract_palettes(args)
    {out, args} = extract_value(args, "--out")
    {screenshots?, test_args} = extract_screenshots(args)

    scan_config = %{
      viewports: viewports,
      check_clipping?: check_clipping?,
      screenshots?: screenshots?,
      palettes: palettes,
      out: out
    }

    cond do
      dir != nil and test_args != [] ->
        Mix.raise("--dir scans files in place and cannot run tests: #{Enum.join(test_args, " ")}")

      dir != nil ->
        run_axe_on_dir(dir, scan_config)

      # No test args - check all existing snapshots
      test_args == [] ->
        run_axe_on_all(scan_config)

      # With args - run tests first, then check new snapshots
      true ->
        run_tests_then_check(test_args, scan_config)
    end
  end

  defp extract_value(args, flag) do
    case Enum.split_while(args, &(&1 != flag and not String.starts_with?(&1, flag <> "="))) do
      {_all, []} -> {nil, args}
      {leading, [^flag, value | rest]} -> {value, leading ++ rest}
      {leading, [^flag]} -> Mix.raise("#{flag} needs a value, got nothing after #{Enum.join(leading, " ")}")
      {leading, [attached | rest]} -> {String.replace_prefix(attached, flag <> "=", ""), leading ++ rest}
    end
  end

  defp extract_palettes(args) do
    case extract_value(args, "--palettes") do
      {nil, args} ->
        {nil, args}

      {spec, args} ->
        # An empty value list would scan nothing and pass, so it is refused too.
        with [attr, values] when attr != "" <- String.split(spec, "=", parts: 2),
             [_ | _] = values <- String.split(values, ",", trim: true) do
          {{attr, values}, args}
        else
          _ -> Mix.raise("Invalid --palettes: #{spec} (expected ATTR=v1,v2,..., e.g. data-palette=light,dark)")
        end
    end
  end

  # --viewports is our flag, not mix test's; strip it before passing the
  # remaining args through. Falls back to the :viewports config key.
  defp extract_viewports(args) do
    case Enum.split_while(args, &(&1 != "--viewports" and not String.starts_with?(&1, "--viewports="))) do
      {_all, []} -> {config_viewports(), args}
      {leading, ["--viewports", spec | rest]} -> take_viewport_spec(spec, leading, rest)
      {leading, ["--viewports=" <> spec | rest]} -> {require_viewport_spec(spec), leading ++ rest}
      {leading, ["--viewports"]} -> {config_viewports(), leading}
    end
  end

  # Consume the following token ONLY when it actually parses as a viewport
  # spec. Consuming it unconditionally silently swallowed the next argument, so
  # `--viewports --screenshots` turned screenshots off and `--viewports
  # test/foo_test.exs` ate the test path and scanned every snapshot instead —
  # both with no error.
  defp take_viewport_spec(spec, leading, rest) do
    case parse_viewport_specs(spec) do
      [] -> {config_viewports(), leading ++ [spec | rest]}
      viewports -> {viewports, leading ++ rest}
    end
  end

  # The attached form is unambiguous: a value that parses to nothing is a typo,
  # never the next argument, so say so rather than silently scanning at a
  # single width.
  defp require_viewport_spec(spec) do
    case parse_viewport_specs(spec) do
      [] -> Mix.raise("Invalid --viewports: #{spec} (expected WxH[,WxH...], e.g. 1440x900,320x800)")
      viewports -> viewports
    end
  end

  defp config_viewports do
    case Application.get_env(:excessibility, :viewports) do
      [_ | _] = viewports -> Enum.filter(viewports, &valid_viewport?/1)
      _ -> []
    end
  end

  defp extract_check_clipping(args) do
    if "--check-clipping" in args do
      {true, List.delete(args, "--check-clipping")}
    else
      {Application.get_env(:excessibility, :check_clipping, false) == true, args}
    end
  end

  # --screenshots is our flag, not mix test's; strip it before passing the
  # remaining args through. Falls back to the :screenshots config key.
  defp extract_screenshots(args) do
    if "--screenshots" in args do
      {true, List.delete(args, "--screenshots")}
    else
      {Application.get_env(:excessibility, :screenshots, false) == true, args}
    end
  end

  defp parse_viewport_specs(spec) do
    spec
    |> String.split(",", trim: true)
    |> Enum.map(fn pair ->
      with [w, h] <- String.split(pair, "x"),
           {width, ""} <- Integer.parse(w),
           {height, ""} <- Integer.parse(h) do
        {width, height}
      else
        _ -> nil
      end
    end)
    |> Enum.filter(&valid_viewport?/1)
  end

  defp valid_viewport?({w, h}) when is_integer(w) and is_integer(h) and w > 0 and h > 0, do: true
  defp valid_viewport?(_), do: false

  defp run_axe_on_all(scan_config) do
    files = list_snapshots()

    if Enum.empty?(files) do
      Mix.shell().info("""
      No snapshots found in #{snapshots_dir()}.

      Run your tests first to generate snapshots:

          mix test

      Or run a specific test:

          mix excessibility test/my_test.exs
      """)

      exit({:shutdown, 0})
    end

    Mix.shell().info("Checking #{length(files)} snapshot(s)...\n")
    run_axe(files, nil, scan_config)
  end

  defp run_axe_on_dir(dir, scan_config) do
    root = Path.expand(dir)

    files =
      root
      |> Path.join("**/*.html")
      |> Path.wildcard()
      |> Enum.reject(&String.ends_with?(&1, [".bad.html", ".good.html"]))
      |> Enum.sort()

    if files == [], do: Mix.raise("No HTML files found under #{root}")

    Mix.shell().info("Checking #{length(files)} page(s) under #{dir}...\n")
    run_axe(files, root, scan_config)
  end

  defp run_tests_then_check(args, scan_config) do
    # Get snapshot count before test
    snapshots_before = list_snapshots()

    # Run mix test with all args passed through
    Mix.shell().info("Running: mix test #{Enum.join(args, " ")}\n")
    {_output, exit_code} = System.cmd("mix", ["test" | args], into: IO.stream(:stdio, :line))

    if exit_code != 0 do
      Mix.shell().error("\nTests failed - skipping accessibility check")
      exit({:shutdown, exit_code})
    end

    # Get new snapshots
    snapshots_after = list_snapshots()
    new_snapshots = snapshots_after -- snapshots_before

    if Enum.empty?(new_snapshots) do
      Mix.shell().info("""

      No new snapshots generated. Make sure your test includes html_snapshot() calls:

          use Excessibility

          test "page is accessible", %{conn: conn} do
            {:ok, view, _html} = live(conn, "/")
            html_snapshot(view)  # <-- Add this
          end
      """)

      exit({:shutdown, 0})
    end

    Mix.shell().info("\n## Accessibility Check\n")
    Mix.shell().info("Checking #{length(new_snapshots)} snapshot(s)...\n")

    run_axe(new_snapshots, nil, scan_config)
  end

  defp list_snapshots do
    snapshots_dir()
    |> Path.join("*.html")
    |> Path.wildcard()
    |> Enum.reject(&String.ends_with?(&1, [".bad.html", ".good.html"]))
    |> Enum.sort()
  end

  # Screenshots are opt-in: a few hundred snapshots x N viewports through a
  # browser costs minutes, so `mix excessibility` stays image-free by default.
  defp screenshot_opts(_target, false), do: []
  defp screenshot_opts(%{shot: shot}, true), do: [screenshot: shot]

  # One entry per page and palette; the rule scan and cross-snapshot checks
  # read the file alone, so only its first entry carries them.
  defp scan_targets(files, root, %{palettes: palettes, out: out}) do
    palette_attrs =
      case palettes do
        nil -> [nil]
        {attr, values} -> Enum.map(values, &{attr, &1})
      end

    Enum.flat_map(files, &file_targets(&1, root, out, palette_attrs))
  end

  defp file_targets(file, root, out, palette_attrs) do
    page = if root, do: Path.relative_to(file, root), else: Path.basename(file)
    stem = page |> String.replace_suffix(".html", "") |> String.replace("/", "--")
    shot_dir = out || Path.dirname(file)

    palette_attrs
    |> Enum.with_index()
    |> Enum.map(fn
      {nil, index} ->
        %{file: file, label: page, attr: nil, first?: index == 0, shot: Path.join(shot_dir, stem <> ".png")}

      {{_, value} = attr, index} ->
        %{
          file: file,
          label: "#{page} [#{value}]",
          attr: attr,
          first?: index == 0,
          shot: Path.join(shot_dir, "#{stem}--#{value}.png")
        }
    end)
  end

  defp axe_scan(url, [], opts), do: Excessibility.Scanner.scan(url, opts)
  defp axe_scan(url, viewports, opts), do: Excessibility.Scanner.scan_viewports(url, viewports, opts)

  defp run_axe(
         files,
         root,
         %{viewports: viewports, check_clipping?: check_clipping?, screenshots?: screenshots?} = scan_config
       ) do
    disable_rules = Application.get_env(:excessibility, :axe_disable_rules, [])
    scan_opts = if disable_rules == [], do: [], else: [disable_rules: disable_rules]
    scan_opts = if check_clipping?, do: [{:check_clipping, true} | clipping_ratio_opts()] ++ scan_opts, else: scan_opts
    lv_rules_enabled? = Application.get_env(:excessibility, :lv_rules_enabled?, true)
    lv_disabled = Application.get_env(:excessibility, :lv_rules_disabled, [])
    lv_opts = [disable: lv_disabled]

    cross_by_file = cross_snapshot_findings(files)

    results =
      Enum.map(scan_targets(files, root, scan_config), fn %{file: file, label: label, attr: attr, first?: first?} =
                                                            target ->
        file_url = "file://" <> Path.expand(file)
        html_attr_opts = if attr, do: [html_attr: attr], else: []
        axe_result = axe_scan(file_url, viewports, screenshot_opts(target, screenshots?) ++ html_attr_opts ++ scan_opts)

        lv_findings =
          if lv_rules_enabled? and first? do
            Excessibility.LiveViewRules.scan_file(file, lv_opts).findings
          else
            []
          end

        cross_findings = if first?, do: Map.get(cross_by_file, file, []), else: []

        {label, axe_result, %{findings: lv_findings ++ cross_findings}}
      end)

    {passed, failed} = Enum.split_with(results, &file_passed?/1)

    write_results(scan_config.out, results)
    print_scan_warnings(results)

    if failed == [] do
      Mix.shell().info("All #{length(passed)} snapshot(s) passed accessibility checks")
    else
      Mix.shell().info("### Issues Found\n")

      Enum.each(failed, fn {label, axe_result, lv_result} ->
        Mix.shell().info("**#{label}**")
        print_axe(axe_result)
        print_lv(lv_result)
      end)

      Mix.shell().info("\n#{length(failed)} file(s) with issues, #{length(passed)} passed")
      exit({:shutdown, 1})
    end
  end

  defp write_results(nil, _results), do: :ok

  defp write_results(out, results) do
    File.mkdir_p!(out)

    pages =
      Enum.map(results, fn {label, axe_result, %{findings: findings}} = result ->
        put_scan_error(
          %{
            page: label,
            passed: file_passed?(result),
            violations: axe_violations(axe_result),
            findings: Enum.map(findings, &Map.take(&1, [:rule, :severity, :selector, :message]))
          },
          axe_result
        )
      end)

    File.write!(Path.join(out, "results.json"), Jason.encode_to_iodata!(%{pages: pages}, pretty: true))
  end

  defp put_scan_error(page, {:error, reason}), do: Map.put(page, :error, format_error(reason))
  defp put_scan_error(page, _), do: page

  defp axe_violations({:ok, %{results: results}}) when is_list(results) do
    Enum.flat_map(results, fn %{viewport: viewport, violations: violations} ->
      Enum.map(violations, &violation_summary(&1, format_viewport(viewport)))
    end)
  end

  defp axe_violations({:ok, %{violations: violations}}), do: Enum.map(violations, &violation_summary(&1, nil))
  defp axe_violations({:error, _reason}), do: []

  defp violation_summary(%{id: id, impact: impact, nodes: nodes}, viewport) do
    %{rule: id, impact: impact, viewport: viewport, elements: length(nodes)}
  end

  # Cross-snapshot checks compare consecutive snapshots of the same test
  # (e.g. content that changed without an aria-live announcement). They only
  # fire on snapshots carrying capture metadata, so this is inert otherwise.
  defp cross_snapshot_findings(files) do
    if Application.get_env(:excessibility, :cross_snapshot_enabled?, true) do
      files
      |> Excessibility.SnapshotDiff.scan_files()
      |> Enum.group_by(fn {file, _finding} -> file end, fn {_file, finding} -> finding end)
    else
      %{}
    end
  end

  defp clipping_ratio_opts do
    case Application.get_env(:excessibility, :clipping_ratio) do
      ratio when is_float(ratio) and ratio > 0 and ratio <= 1 -> [clipping_ratio: ratio]
      _ -> []
    end
  end

  defp file_passed?({_file, {:ok, %{results: results}}, %{findings: []}}) when is_list(results),
    do: Enum.all?(results, &result_clean?/1)

  defp file_passed?({_file, {:ok, %{violations: _} = report}, %{findings: []}}), do: result_clean?(report)
  defp file_passed?(_), do: false

  defp result_clean?(%{violations: []} = result), do: clipping_clean?(Map.get(result, :clipping))
  defp result_clean?(_), do: false

  defp clipping_clean?(%{clipped: [_ | _]}), do: false
  defp clipping_clean?(_), do: true

  # Scan warnings (e.g. a missing stylesheet) mean the axe numbers can't be
  # trusted, so they must surface even when every file passes.
  defp print_scan_warnings(results) do
    Enum.each(results, fn
      {label, {:ok, %{warnings: [_ | _] = warnings}}, _lv_result} ->
        Mix.shell().info("WARNING #{label}:")
        Enum.each(warnings, &Mix.shell().info("  #{&1}"))

      _ ->
        :ok
    end)
  end

  defp print_axe({:ok, %{results: results}}) when is_list(results) do
    Enum.each(results, &print_viewport_result/1)
  end

  defp print_axe({:ok, %{violations: violations} = report}) do
    if violations != [], do: format_violations(violations)
    print_clipping(Map.get(report, :clipping))
  end

  defp print_axe({:error, reason}), do: Mix.shell().info("  Error: #{format_error(reason)}\n")

  defp print_viewport_result(%{viewport: viewport, violations: violations} = result) do
    if not result_clean?(result) do
      Mix.shell().info("  @#{format_viewport(viewport)}:")
      if violations != [], do: format_violations(violations)
      print_clipping(Map.get(result, :clipping))
    end
  end

  defp print_clipping(%{clipped: [_ | _] = clipped, page_overflow?: overflow?}) do
    Enum.each(clipped, fn clip ->
      Mix.shell().info(
        "    [CLIPPED] #{clip.selector} — #{clip.visible}px of #{clip.width}px visible " <>
          "(#{round(clip.ratio * 100)}%)"
      )
    end)

    if overflow?, do: Mix.shell().info("    page has horizontal overflow at this width")
  end

  defp print_clipping(_), do: :ok

  defp format_viewport({w, h}), do: "#{w}x#{h}"
  defp format_viewport(other), do: inspect(other)

  defp print_lv(%{findings: []}), do: :ok

  defp print_lv(%{findings: findings}) do
    Mix.shell().info("  Rule issues:")

    Enum.each(findings, fn %{rule: rule, severity: severity, message: message, selector: selector} ->
      label = severity |> Atom.to_string() |> String.upcase()
      Mix.shell().info("    [#{label}] #{rule} @ #{selector}")
      Mix.shell().info("      #{message}\n")
    end)
  end

  defp format_violations(violations) do
    Enum.each(violations, fn %{
                               id: id,
                               impact: impact,
                               description: description,
                               help_url: help_url,
                               nodes: nodes
                             } ->
      impact_label = impact |> impact_label() |> String.upcase()
      Mix.shell().info("  [#{impact_label}] #{id}: #{description}")

      if help_url != "" do
        Mix.shell().info("    Help: #{help_url}")
      end

      Mix.shell().info("    #{length(nodes)} element(s) affected\n")
    end)
  end

  defp impact_label(nil), do: "unknown"
  defp impact_label(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp impact_label(other), do: to_string(other)

  defp format_error(:timeout), do: "scan timed out"
  defp format_error({:http_error, status}), do: "HTTP #{status}"
  defp format_error({:navigation_failed, msg}), do: "navigation failed: #{msg}"
  defp format_error({:playwright_error, msg}), do: msg
  defp format_error({:invalid_url, reason}), do: "invalid URL (#{reason})"
  defp format_error(other), do: inspect(other)
end
