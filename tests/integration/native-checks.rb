# The checks that the lint roles make themselves, with tasks and templates and no script: the comment budget, the documents,
# the changelog, the version of an image and the structure of a Go module. The older workflows make most of them in Bash, and
# their own tests hold those to the same faults. Every case is a host with a repository of its own, and one play judges them all.
require "etc"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
CALLED = "on:\n  workflow_call:\n    inputs: {}\n".freeze
README = "Run `cmd/one`, call reusable-a.yml, take the role ns.col.my_role. [Guide](docs/guide.md), see tools/helper_x.py.\n".freeze
DOCS = { "README.md" => README, "docs/guide.md" => "# Guide\n", "docs/README.md" => "# Pages\n", "docs/adr/1.md" => "# One\n", "go.mod" => "module x\n",
         "cmd/one/main.go" => "", ".github/workflows/reusable-a.yml" => CALLED, ".github/workflows/ci.yml" => "on: push\njobs: {}\n", "tools/helper_x.py" => "",
         "col/galaxy.yml" => "", "col/roles/my_role/README.md" => "# my_role\n", "col/roles/my_role/tasks/main.yml" => "", "CHANGELOG.md" => "tools/old_x.py\n",
         "other/roles/plain/tasks/main.yml" => "", "other/cmd/tool/main.go" => "" }.freeze
def image(version, extra = "") = "# syntax=docker/dockerfile:1\nARG RELEASE=#{version}\nFROM scratch\n#{extra}ARG RELEASE\n"
IMAGES = { "a/Dockerfile" => image("v1.2.9"), "b/Dockerfile" => image("v0.4.0"), "ci/runner.Dockerfile" => "FROM scratch\n", "README.md" => "# R\n" }.freeze
MOD = "module github.com/Owner/Repo\n\ngo 1.24\n".freeze
LIB = "package lib\n\n// Name returns a name.\nfunc Name() string { return \"x\" }\n".freeze
GO = { "go.mod" => MOD, "lib.go" => LIB, "lib_test.go" => "package lib\n" }.freeze
TAKEN = "which the pull request takes away."
NEWS = "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- One\n  and more.\n- Two\n\n### Fixed\n\nProse.\n\n## [1.10.0] - 2026-12-01\n\n- Old\n\n## [1.9.2] - 2026-11-30 [YANKED]\n\n## [0.1.0] - 2025-01-31\n\n### Whatever\n".freeze
news = ->(from, to) { { "CHANGELOG.md" => NEWS.sub(from, to).tap { |text| raise "no #{from}" if text == NEWS } } }
count = ->(path, code, comment = 0, language = "Go") { { "Name" => language, "Files" => [{ "Location" => path, "Code" => code, "Comment" => comment }] } }
LEAN = [count.call("main.go", 900, 100), count.call("lib.py", 90, 10, "Python")].freeze

# check => { case => [what the base holds, what the pull request changes (nil takes away), what has to be said, or nil where it passes, variables] }
CASES = {
  "documents" => {
    "all named" => [DOCS, {}, nil],
    "no document at all" => [{ "a.txt" => "" }, {}, nil],
    "gone with its mention" => [DOCS, { "tools/helper_x.py" => nil, "README.md" => README.sub(", see tools/helper_x.py", "") }, nil],
    "gone, only the changelog tells" => [DOCS, { "tools/helper_x.py" => nil, "tools/new.py" => "", "README.md" => README.sub("tools/helper_x.py", "it"), "CHANGELOG.md" => "helper_x.py is gone\n" }, nil],
    "a plain word gone" => [DOCS, { "other/cmd/tool/main.go" => nil, "README.md" => "#{README}main tool\n" }, nil],
    "gone on a push" => [DOCS, { "tools/helper_x.py" => nil }, nil, { "pre_commit_common_event" => "push" }],
    "a role lives on as a play" => [DOCS, { "col/roles/my_role/README.md" => nil, "col/roles/my_role/tasks/main.yml" => nil, "col/playbooks/my_role.yml" => "" }, nil],
    "a new command" => [DOCS, { "cmd/two/main.go" => "", "cmd/two/README.md" => "# two\n" }, "file=cmd/two,line=1,title=Documents::No document names the command two."],
    "a new role" => [DOCS, { "col/roles/my_other/README.md" => "# my_other\n" }, "file=col/roles/my_other,line=1,title=Documents::No document names the role my_other."],
    "a new workflow" => [DOCS, { ".github/workflows/b.yaml" => CALLED, "docs/guide.md" => "ab.yaml, b.yaml-x\n" }, "No document names the reusable workflow b.yaml."],
    "a new page" => [DOCS, { "docs/how,to.md" => "how,to.md\n" }, "file=docs/how%2Cto.md,line=1,title=Documents::No document names the page how,to.md."],
    "a file gone" => [DOCS, { "tools/helper_x.py" => nil }, "file=README.md,line=1,title=Documents::This names tools/helper_x.py, #{TAKEN}"],
    "a file moved" => [DOCS, { "tools/helper_x.py" => nil, "tools/helper_y.py" => "", "docs/guide.md" => "# Guide\n\nRun helper_x.py.\n", "README.md" => README.sub("tools/helper_x.py", "it") },
                       "file=docs/guide.md,line=3,title=Documents::This names tools/helper_x.py, #{TAKEN}"],
    "a role gone" => [DOCS, { "col/roles/my_role/README.md" => nil, "col/roles/my_role/tasks/main.yml" => nil }, "This names col/roles/my_role, #{TAKEN}"]
  },
  "changelog" => {
    "in shape" => [{ "CHANGELOG.md" => NEWS }, {}, nil], "nothing new" => [{ "CHANGELOG.md" => "# Changelog\n\n## [Unreleased]\n" }, {}, nil], "none here" => [{ "README.md" => "# R\n" }, {}, nil],
    "an example in a fence" => [news.call("Prose.", "```text\n## not a heading\n```"), {}, "Nothing stands under Fixed."],
    "a fence below prose" => [news.call("Prose.", "Prose:\n\n```text\n## not a heading\n```"), {}, nil],
    "written from fragments" => [{ "c/CHANGELOG.md" => "v1\n==\n", "c/changelogs/config.yaml" => "" }, {}, nil],
    "of somebody else" => [{ "vendor/x/CHANGELOG.md" => "# x\n" }, {}, nil],
    "no unreleased" => [news.call("## [Unreleased]\n\n### Added\n\n- One\n  and more.\n- Two\n\n### Fixed\n\nProse.\n\n", ""), {}, "file=CHANGELOG.md,line=1,title=Changelog::There is no section ## [Unreleased]."],
    "unreleased below" => [{ "CHANGELOG.md" => "# C\n\n## [1.0.0] - 2026-12-01\n\n- Old\n\n## [Unreleased]\n" }, {}, "file=CHANGELOG.md,line=7,title=Changelog::## [Unreleased] is the first section"],
    "unreleased twice" => [news.call("## [1.10.0]", "## [Unreleased]\n\n## [1.10.0]"), {}, "is the first section, and there is one of it."],
    "no date" => [news.call("## [1.10.0] - 2026-12-01", "## [1.10.0]"), {}, "file=CHANGELOG.md,line=15,title=Changelog::This heading has to read"],
    "no brackets" => [news.call("## [1.10.0]", "## 1.10.0"), {}, "This heading has to read"], "with a v" => [news.call("[1.10.0]", "[v1.10.0]"), {}, "This heading has to read"],
    "no such month" => [news.call("2026-12-01", "2026-13-01"), {}, "This heading has to read"],
    "no notes" => [news.call("- Old\n\n", ""), {}, "line=15,title=Changelog::Version 1.10.0 has no notes"],
    "out of order" => [news.call("## [1.9.2]", "## [1.11.0]"), {}, "Version 1.11.0 stands below 1.10.0."], "a version twice" => [news.call("## [1.9.2]", "## [1.10.0]"), {}, "Version 1.10.0 stands below 1.10.0."],
    "another heading" => [news.call("### Added", "### New"), {}, "line=5,title=Changelog::New is none of Added, Changed, Deprecated, Removed, Fixed, Security."],
    "a heading twice" => [news.call("### Fixed", "### Added"), {}, "There is a heading Added under ## [Unreleased] already."],
    "an empty heading" => [news.call("### Fixed", "### Security\n\n### Fixed"), {}, "Nothing stands under Security."],
    "no heading" => [news.call("### Added\n\n", ""), {}, "line=5,title=Changelog::An entry stands under one of Added"],
    "in a folder" => [{ "CHANGELOG.md" => NEWS, "mod/CHANGELOG.md" => "# C\n\n## [Unreleased]\n\n- One\n" }, {}, "file=mod/CHANGELOG.md,line=5"]
  },
  "comments" => {
    "lean" => [LEAN, nil, nil], "exactly on budget" => [LEAN + [count.call("edge.go", 60, 40)], nil, nil], "short" => [LEAN + [count.call("doc.go", 2, 20)], nil, nil],
    "prose hides nothing" => [[count.call("a.go", 70, 30), count.call("README.md", 10_000, 0, "Markdown")], nil, "::error title=Comment budget::the repository is 30% comments; the budget is 25%"],
    "a file over" => [LEAN + [count.call("chatty.go", 33, 27)], nil, "::error file=chatty.go,title=Comment budget::chatty.go is 45% comments (27 comment and 33 code lines); the budget is 40%"],
    "just over" => [LEAN + [count.call("more.go", 9000, 100), count.call("edge.go", 1499, 1001)], nil, "edge.go is 40% comments"],
    "another budget" => [[count.call("a.go", 70, 30)], nil, nil, { "pre_commit_common_comment_budget_total" => 30 }],
    "another least size" => [LEAN + [count.call("doc.go", 2, 20)], nil, "doc.go is 90.9% comments", { "pre_commit_common_comment_budget_min_lines" => 10 }]
  },
  "version" => {
    "nothing about an image" => [IMAGES, { "README.md" => "# Read\n" }, nil],
    "raised by its number" => [IMAGES, { "a/Dockerfile" => image("v1.2.10", "COPY a /\n") }, nil],
    "a new image" => [IMAGES, { "c/Dockerfile" => image("v0.1.0") }, nil], "an image gone" => [IMAGES, { "b/Dockerfile" => nil }, nil],
    "handed in" => [IMAGES, { "t/one/Dockerfile" => image('""'), "t/two/Dockerfile" => image("''"), "t/three/Dockerfile" => image("") }, nil],
    "kept on a push" => [IMAGES, { "a/Dockerfile" => image("v1.2.9", "COPY a /\n") }, nil, { "pre_commit_container_event" => "push" }],
    "kept" => [IMAGES, { "a/Dockerfile" => image("v1.2.9", "COPY a /\n") }, "file=a/Dockerfile,title=Image version::This Dockerfile changed and RELEASE stayed v1.2.9."],
    "back" => [IMAGES, { "a/Dockerfile" => image("v1.2.8") }, "RELEASE went backwards, from v1.2.9 to v1.2.8."],
    "no version" => [IMAGES, { "a/Dockerfile" => image("1.3.0") }, "RELEASE has to read vX.Y.Z."], "in quotes" => [IMAGES, { "a/Dockerfile" => image('"v1.3.0"') }, "RELEASE has to read vX.Y.Z."],
    "lost" => [IMAGES, { "a/Dockerfile" => "FROM scratch\n" }, "This Dockerfile held its version as 'ARG RELEASE=v1.2.9' and no longer does."],
    "emptied" => [IMAGES, { "a/Dockerfile" => image('""') }, "no longer does."],
    "one of two" => [IMAGES, { "a/Dockerfile" => image("v1.3.0"), "b/Dockerfile" => image("v0.4.0", "COPY b /\n") }, "file=b/Dockerfile"],
    "none here" => [{ "Dockerfile" => "FROM scratch\n" }, {}, "nothing this check could hold"]
  },
  "structure" => {
    "sound" => [GO, {}, nil], "lower case" => [GO.merge("go.mod" => MOD.sub("Owner/Repo", "owner/repo")), {}, nil], "second major" => [GO.merge("go.mod" => MOD.sub("Repo", "Repo/v2")), {}, nil],
    "empty files" => [GO.merge("a.txt" => "", "b.txt" => ""), {}, nil], "equal test data" => [GO.merge("testdata/a" => "same\n", "x/testdata/b" => "same\n"), {}, nil],
    "a getter in a test" => [GO.merge("lib_test.go" => "package lib\n\nfunc GetHelper() {}\n"), {}, nil],
    "getters allowed" => [GO.merge("get.go" => "package lib\n\nfunc GetName() string { return Name() }\n"), {}, nil, { "pre_commit_go_get_accessors_enabled" => true }],
    "equal go.sum" => [GO.merge("a/go.mod" => MOD.sub("Repo", "Repo/a"), "a/go.sum" => "same\n", "b/go.mod" => MOD.sub("Repo", "Repo/b"), "b/go.sum" => "same\n"), {}, nil],
    "another path" => [GO.merge("go.mod" => MOD.sub("Owner/Repo", "Other/Repo")), {}, "::error title=Go structure::go.mod names the module github.com/Other/Repo, and it has to be github.com/Owner/Repo:"],
    "first major in the path" => [GO.merge("go.mod" => MOD.sub("Repo", "Repo/v1")), {}, "it has to be github.com/Owner/Repo:"],
    "a local replace" => [GO.merge("go.mod" => "#{MOD}\nreplace example.com/x => ../x\n"), {}, "points at a directory"],
    "a replace" => [GO.merge("go.mod" => "#{MOD}\nreplace example.com/x => example.com/y v1.0.0\n"), {}, "a replace or an exclude"],
    "an exclude" => [GO.merge("go.mod" => "#{MOD}\nexclude example.com/x v1.0.0\n"), {}, "a replace or an exclude"],
    "our own commit" => [GO.merge("go.mod" => "#{MOD}\nrequire github.com/owner/other v0.0.0-20250101000000-0123456789ab\n"), {}, "is no release (github.com/owner/other)"],
    "testify" => [GO.merge("go.mod" => "#{MOD}\nrequire github.com/stretchr/testify v1.9.0\n"), {}, "is required directly (github.com/stretchr/testify)"],
    "testify of another" => [GO.merge("go.mod" => "#{MOD}\nrequire github.com/stretchr/testify v1.9.0 // indirect\n"), {}, nil],
    "a getter" => [GO.merge("get.go" => "package lib\n\nfunc (x *T) GetName() string { return Name() }\n"), {}, "exported Get names: a name states the verb of the work, such as Read, Load, Check, List or Run: get.go:3: func (x"],
    "kept twice" => [GO.merge("a.txt" => "same\n", "b/c.txt" => "same\n"), {}, "byte-identical files in two places: each has one home and is imported or linked from there: a.txt  b/c.txt"]
  }
}.freeze
# The role, its task file, the name of the check in the reports, and what a case tells the role of its files.
ROLES = { "documents" => %w[common documents documents], "changelog" => %w[common changelog changelog], "comments" => ["common", "comments", "comment budget"], "version" => ["container", "version", "image version"], "structure" => %w[go structure structure] }.freeze

Dir.mktmpdir("native-") do |dir|
  dir = File.realpath(dir)
  hosts = {}
  CASES.each do |check, cases|
    cases.each do |name, (base, change, _, given)|
      repo = File.join(dir, "repos", "#{check}-#{name.tr(' ,.', '-')}")
      temp = File.join(dir, "account/units", File.basename(repo), "temp")
      git = ->(*args) { system("git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *args, out: File::NULL, err: File::NULL, exception: true) }
      put = lambda do |files|
        files.each do |path, text|
          full = File.join(repo, path)
          next FileUtils.rm(full) if text.nil?
          FileUtils.mkdir_p(File.dirname(full))
          File.write(full, text)
        end
        git.call("add", "-A")
        git.call("commit", "--allow-empty", "-qm", "x")
      end
      system("git", "init", "-q", repo, exception: true)
      put.call(check == "comments" ? {} : base)
      put.call(change || {})
      FileUtils.mkdir_p(temp)
      File.write(File.join(temp, "scc.json"), JSON.generate(base)) if check == "comments"
      tracked = Dir.chdir(repo) { IO.popen(%w[git ls-files -z], &:read) }.split("\0").grep_v(%r{(^|/)testdata/})
      hosts[File.basename(repo)] = {
        "pre_commit_source" => repo, "pre_commit_commit" => IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp, "pre_commit_tracked" => tracked,
        "pre_commit_files" => tracked.grep(/Dockerfile/), "pre_commit_folder" => ".", "pre_commit_common_event" => "pull_request", "pre_commit_container_event" => "pull_request",
        "pre_commit_container_version_argument" => "RELEASE", "pre_commit_linters" => {}
      }.merge(given || {})
    end
  end
  # Nothing changes its account here, and no account is made: the scenarios of the roles do that.
  me = { "ansible_connection" => "local", "ansible_python_interpreter" => "{{ ansible_playbook_python }}", "ansible_become" => false, "pre_commit_work" => dir, "pre_commit_hooks_file" => "",
         "pre_commit_hook_ids" => [], "pre_commit_languages" => [], "pre_commit_unit_owner" => Process.uid.to_s, "pre_commit_unit_group" => Process.gid.to_s,
         "pre_commit_unit_account" => Etc.getpwuid.name, "pre_commit_unit_account_group" => Etc.getgrgid(Process.gid).name }
  groups = CASES.to_h { |check, _| [check, { "hosts" => hosts.select { |host, _| host.start_with?("#{check}-") } }] }
  File.write(File.join(dir, "hosts.yml"), YAML.dump("all" => { "vars" => me, "children" => groups }))
  plays = ROLES.map do |check, (role, file, _)|
    { "name" => check, "hosts" => check, "gather_facts" => false, "tasks" => [{ "name" => "Judge", "ansible.builtin.include_role" => { "name" => "get_sybers.pre_commit.pre_commit_#{role}", "tasks_from" => file } }] }
  end
  File.write(File.join(dir, "judge.yml"), YAML.dump(plays))
  env = { "LANG" => "C.UTF-8", "ANSIBLE_COLLECTIONS_PATH" => ROOT, "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "false", "ANSIBLE_HOME" => File.join(dir, "home"), "ANSIBLE_FORKS" => "12", "ANSIBLE_PIPELINING" => "true",
          "ANSIBLE_LOCALHOST_WARNING" => "false", "GITHUB_REPOSITORY" => "Owner/Repo", "GOTOOLCHAIN" => "local", "GOFLAGS" => "-mod=mod" }
  out, status = Open3.capture2e(env, "ansible-playbook", "-i", "hosts.yml", "--skip-tags", "account", "judge.yml", chdir: dir)
  fail!("the play: #{out.lines.grep(/^(?:fatal|\[ERROR|TASK|Origin|.*Error)/).last(40).join}") unless status.success?
  wrong = CASES.flat_map do |check, cases|
    cases.filter_map do |name, (_, _, said)|
      host = "#{check}-#{name.tr(' ,.', '-')}"
      file = File.join(dir, "reports", "#{host} #{ROLES[check].last}.log")
      next "#{check}: #{name}: no report" unless File.file?(file)
      ending, *rest = File.readlines(file, chomp: true)
      # GitHub reads %25 in a command as the sign itself.
      text = rest.join("\n").gsub("%25", "%")
      errors = rest.grep(/^::error/)
      next if said ? ending == "failed" && errors.size == 1 && text.include?(said) : ending == "passed" && errors.empty?
      "#{check}: #{name}: #{ending}: #{text}"
    end
  end
  fail!("#{wrong.size} of #{hosts.size}:\n#{wrong.join("\n")}") unless wrong.empty?
  puts "native checks: ok (#{hosts.size} cases)"
end
