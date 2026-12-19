require "json"
require "tmpdir"

RSpec.describe Herkko::GithubCi do
  let(:shell) { FakeShell.new }
  let(:sha) { "a" * 40 }
  let(:run_list_command) { ["gh", "run", "list", "--commit", sha, "--limit", "100", "--json", "workflowName,status,conclusion,url"] }
  let(:commit_command) { ["gh", "api", "repos/{owner}/{repo}/commits/#{sha}", "--silent"] }

  around do |example|
    Dir.mktmpdir("herkko-github-ci") { |directory| Dir.chdir(directory) { example.run } }
  end

  def run(workflow_name: "CI", status: "completed", conclusion: "success")
    {
      "workflowName" => workflow_name,
      "status" => status,
      "conclusion" => conclusion,
      "url" => "https://github.com/acme/app/actions/runs/#{workflow_name.hash.abs}"
    }
  end

  def status_for_runs(*runs)
    shell.on_capture(*run_list_command, stdout: JSON.generate(runs))
    status_for_sha
  end

  def status_for_sha
    result = nil
    stdout, _stderr = capture_output { result = described_class.new(shell).status_for(sha) }
    [result, stdout]
  end

  it "is green when every workflow run succeeded" do
    result, _stdout = status_for_runs(run)

    expect(result).to eq(:green)
  end

  it "is red when a workflow run failed and names it" do
    failing = run(workflow_name: "Tests", conclusion: "failure")

    result, stdout = status_for_runs(run, failing)

    expect(result).to eq(:red)
    expect(stdout).to include("Tests")
    expect(stdout).to include(failing["url"])
  end

  it "is red when one run failed even if another is still in progress" do
    result, _stdout = status_for_runs(
      run(workflow_name: "Tests", conclusion: "failure"),
      run(workflow_name: "Lint", status: "in_progress", conclusion: nil)
    )

    expect(result).to eq(:red)
  end

  it "is yellow while a run is in progress" do
    result, _stdout = status_for_runs(run(status: "in_progress", conclusion: nil))

    expect(result).to eq(:yellow)
  end

  it "is queued while a run is queued" do
    result, _stdout = status_for_runs(run(status: "queued", conclusion: nil))

    expect(result).to eq(:queued)
  end

  # The fake SHA isn't in any git repo, so herkko can't read its workflow
  # files and must assume there are some.
  it "is queued when there are no runs yet" do
    result, stdout = status_for_runs

    expect(result).to eq(:queued)
    expect(stdout).to include("No CI runs for this commit yet.")
  end

  it "treats a skipped run as passing" do
    result, _stdout = status_for_runs(run(conclusion: "skipped"))

    expect(result).to eq(:green)
  end

  it "is not pushed when GitHub does not have the commit, without listing runs" do
    shell.on_capture(*commit_command, exitstatus: 1, stderr: "gh: No commit found for SHA: #{sha} (HTTP 422)\n")

    result, _stdout = status_for_sha

    expect(result).to eq(:not_pushed)
    expect(shell.commands).not_to include(run_list_command)
  end

  it "is unknown when GitHub rejects the request, and says why" do
    shell.on_capture(*commit_command, exitstatus: 1, stderr: "gh: HTTP 401: Bad credentials\n")

    result, stdout = status_for_sha

    expect(result).to eq(:unknown)
    expect(stdout).to include("Bad credentials")
  end

  it "is unknown when gh is not installed, and says how to install it" do
    shell.on_capture("gh", "--version", raises: Errno::ENOENT)

    result, stdout = status_for_sha

    expect(result).to eq(:unknown)
    expect(stdout).to include("brew install gh")
  end

  it "is unknown when listing runs fails" do
    shell.on_capture(*run_list_command, exitstatus: 1, stderr: "boom\n")

    result, _stdout = status_for_sha

    expect(result).to eq(:unknown)
  end

  describe "for a commit in a git project" do
    let(:project) { GitProject.new }
    let(:sha) { project.head_sha }

    around do |example|
      Dir.chdir(project.path) { example.run }
    ensure
      project.cleanup
    end

    def gh_commands
      shell.commands.select { |command| command.first == "gh" }
    end

    it "is not used, without calling gh, when the commit has no workflow files" do
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")

      result, _stdout = status_for_sha

      expect(result).to eq(:not_used)
      expect(gh_commands).to eq([])
    end

    it "is not used when gh is not installed and the commit has no workflow files" do
      shell.on_capture("gh", "--version", raises: Errno::ENOENT)
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")

      result, stdout = status_for_sha

      expect(result).to eq(:not_used)
      expect(stdout).not_to include("brew install gh")
    end

    it "ignores workflow files that are not committed" do
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")
      project.write(".github/workflows/ci.yml", "name: CI\n")

      result, _stdout = status_for_sha

      expect(result).to eq(:not_used)
    end

    it "asks GitHub when the commit has a workflow file" do
      project.write(".github/workflows/ci.yml", "name: CI\n")
      project.commit("Add CI")

      result, _stdout = status_for_runs(run)

      expect(result).to eq(:green)
      expect(gh_commands).to include(run_list_command)
    end
  end
end
