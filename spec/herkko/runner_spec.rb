require "json"

RSpec.describe Herkko::Runner do
  let(:shell) { FakeShell.new }
  let(:migrate_command) { ["heroku", "run", "rake", "db:migrate", "-r", "production"] }
  let(:restart_command) { ["heroku", "restart", "-r", "production"] }

  around do |example|
    @project = GitProject.new
    begin
      Dir.chdir(@project.path) { example.run }
    ensure
      @project.cleanup
    end
  end

  attr_reader :project

  def run_herkko(*argv)
    result = nil
    stdout, _stderr = capture_output { result = described_class.new(argv, shell: shell).call }
    [result, stdout]
  end

  def set_up_deployed_project
    project.write("README.md", "hello\n")
    project.commit("Initial commit")
    project.mark_head_as_deployed
    @deployed_sha = project.head_sha
  end

  describe "argument parsing" do
    it "splits environment, command and arguments" do
      runner = described_class.new(%w[production deploy --force --maintenance-mode], shell: shell)

      expect(runner.environment).to eq("production")
      expect(runner.command).to eq("deploy")
      expect(runner.arguments).to eq(["--force", "--maintenance-mode"])
      expect(runner.forced?).to be(true)
    end

    it "leaves arguments nil when there are none" do
      runner = described_class.new(%w[production deploy], shell: shell)

      expect(runner.arguments).to be_nil
      expect(runner.forced?).to be_falsy
    end
  end

  describe "#call" do
    it "prints the version" do
      _result, stdout = run_herkko("--version")

      expect(stdout).to include("Herkko 0.0.21")
    end

    it "prints the usage for help" do
      _result, stdout = run_herkko("help")

      expect(stdout).to include("## Commands")
    end

    it "prints the usage when the command is missing" do
      _result, stdout = run_herkko("production")

      expect(stdout).to include("## Commands")
      expect(shell.commands).to be_empty
    end

    it "returns true for the version and for help" do
      expect(run_herkko("--version").first).to be(true)
      expect(run_herkko("help").first).to be(true)
    end

    it "returns false when the command is missing" do
      result, _stdout = run_herkko("production")

      expect(result).to be(false)
    end

    it "returns false when the proxied heroku command fails" do
      shell.on_stream("heroku", "logs", "-rstaging", returns: false)

      result, _stdout = run_herkko("staging", "logs")

      expect(result).to be(false)
    end

    it "proxies unknown commands to heroku" do
      run_herkko("staging", "logs", "--tail")

      expect(shell.commands).to eq([["heroku", "logs", "--tail", "-rstaging"]])
    end

    it "runs the console" do
      run_herkko("production", "console")

      expect(shell.commands).to eq([["heroku", "run", "rails", "console", "-r", "production"]])
    end

    it "runs the seed" do
      run_herkko("production", "seed")

      expect(shell.commands).to eq([["heroku", "run", "rake", "db:seed", "-r", "production"]])
    end

    it "migrates and then restarts" do
      run_herkko("production", "migrate")

      expect(shell.commands).to eq([migrate_command, restart_command])
    end

    it "does not restart when the migration fails" do
      shell.on_stream(*migrate_command, returns: false)

      run_herkko("production", "migrate")

      expect(shell.commands).to eq([migrate_command])
    end
  end

  describe "dispatching commands" do
    it "proxies a public helper method name to heroku instead of running it" do
      set_up_deployed_project
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")

      run_herkko("production", "push_new_code")

      expect(shell.non_git_commands).to eq([["heroku", "push_new_code", "-rproduction"]])
      expect(project.remote_master_sha).to eq(@deployed_sha)
    end

    it "proxies a Ruby method name to heroku" do
      run_herkko("production", "clone")

      expect(shell.non_git_commands).to eq([["heroku", "clone", "-rproduction"]])
    end

    it "proxies the name of the dispatch method itself without recursing" do
      run_herkko("production", "call")

      expect(shell.non_git_commands).to eq([["heroku", "call", "-rproduction"]])
    end

    it "lists exactly the commands documented in usage.txt" do
      usage = File.read(File.expand_path("../../usage.txt", __dir__))
      documented = usage.split("## Commands").last.split("###").first
        .lines.select { |line| line.include?("|") }
        .map { |line| line.split("|").first.strip }

      expect(described_class::COMMANDS).to match_array(documented)
    end
  end

  describe "#deploy with --skip-ci-check" do
    before do
      set_up_deployed_project
      project.write("app.rb", "puts 1\n")
    end

    def commit_and_deploy(*extra_arguments)
      project.commit("Add app")
      run_herkko("production", "deploy", "--skip-ci-check", *extra_arguments)
    end

    it "pushes HEAD and skips migrating when no migrations changed" do
      _result, stdout = commit_and_deploy

      expect(project.remote_master_sha).to eq(project.head_sha)
      expect(stdout).to include("Add app")
      expect(stdout).to include("No need to migrate.")
      expect(shell.non_git_commands).to eq([])
    end

    it "migrates and restarts when migrations changed" do
      project.write("db/migrate/20260101000000_create_widgets.rb", "# migration\n")

      commit_and_deploy

      expect(shell.non_git_commands).to eq([migrate_command, restart_command])
    end

    it "leaves migrating to the release phase when the Procfile defines one" do
      project.write("db/migrate/20260101000000_create_widgets.rb", "# migration\n")
      project.write("Procfile", "web: bin/rails server\nrelease: bin/rails db:migrate\n")

      _result, stdout = commit_and_deploy

      expect(shell.non_git_commands).to eq([])
      expect(stdout).to include("Release Phase")
    end

    it "wraps the deployment in maintenance mode when asked" do
      commit_and_deploy("--maintenance-mode")

      expect(shell.non_git_commands).to eq([
        ["heroku", "maintenance:on", "-r", "production"],
        ["heroku", "maintenance:off", "-r", "production"]
      ])
    end

    it "returns true when the deployment succeeds" do
      result, _stdout = commit_and_deploy

      expect(result).to be(true)
    end

    it "stops when the push is rejected" do
      project.reject_pushes
      project.write("db/migrate/20260101000000_create_widgets.rb", "# migration\n")
      project.write("after_deployment.md", "Check the site loads\n")

      result, stdout = commit_and_deploy

      expect(result).to be(false)
      expect(shell.non_git_commands).to eq([])
      expect(stdout).to include("Pushing to production failed")
      expect(stdout).not_to include("Check the site loads")
    end

    it "fails when the migration fails" do
      project.write("db/migrate/20260101000000_create_widgets.rb", "# migration\n")
      shell.on_stream(*migrate_command, returns: false)

      result, _stdout = commit_and_deploy

      expect(result).to be(false)
    end

    it "notes that the seed file changed" do
      project.write("db/seeds.rb", "puts 1\n")

      _result, stdout = commit_and_deploy

      expect(stdout).to include("Seed file seem the have changed")
    end

    it "prints the after deployment instructions" do
      project.write("after_deployment.md", "Check the site loads\n")

      _result, stdout = commit_and_deploy

      expect(stdout).to include("Check the site loads")
    end

    describe "with --maintenance-mode" do
      let(:maintenance_on) { ["heroku", "maintenance:on", "-r", "production"] }
      let(:maintenance_off) { ["heroku", "maintenance:off", "-r", "production"] }

      before { project.write("db/migrate/20260101000000_create_widgets.rb", "# migration\n") }

      it "turns maintenance mode off after a finished deployment" do
        result, stdout = commit_and_deploy("--maintenance-mode")

        expect(result).to be(true)
        expect(shell.non_git_commands).to eq([maintenance_on, migrate_command, restart_command, maintenance_off])
        expect(stdout).not_to include("still ON")
      end

      it "leaves maintenance mode on and says how to turn it off when the migration fails" do
        shell.on_stream(*migrate_command, returns: false)

        result, stdout = commit_and_deploy("--maintenance-mode")

        expect(result).to be(false)
        expect(shell.non_git_commands).to eq([maintenance_on, migrate_command])
        expect(stdout).to include("When the app is ready, turn it off with: heroku maintenance:off -r production")
      end

      it "leaves maintenance mode on when the push is rejected" do
        project.reject_pushes

        result, stdout = commit_and_deploy("--maintenance-mode")

        expect(result).to be(false)
        expect(shell.non_git_commands).to eq([maintenance_on])
        expect(stdout).to include("still ON")
      end

      it "leaves maintenance mode on and re-raises when interrupted during the migration" do
        shell.on_stream(*migrate_command, raises: Interrupt)
        project.commit("Add app")

        stdout, _stderr = capture_output do
          expect { described_class.new(%w[production deploy --skip-ci-check --maintenance-mode], shell: shell).call }.to raise_error(Interrupt)
        end

        expect(stdout).to include("still ON")
        expect(shell.non_git_commands).not_to include(maintenance_off)
      end

      it "does not deploy when maintenance mode cannot be turned on" do
        shell.on_stream(*maintenance_on, returns: false)

        result, stdout = commit_and_deploy("--maintenance-mode")

        expect(result).to be(false)
        expect(shell.non_git_commands).to eq([maintenance_on])
        expect(project.remote_master_sha).to eq(@deployed_sha)
        expect(stdout).to include("Could not turn on maintenance mode")
      end

      it "reports that maintenance mode is still on when turning it off fails" do
        shell.on_stream(*maintenance_off, returns: false)

        result, stdout = commit_and_deploy("--maintenance-mode")

        expect(result).to be(false)
        expect(stdout).to include("still ON")
      end

      it "says nothing about maintenance mode when it was not asked for" do
        shell.on_stream(*migrate_command, returns: false)

        _result, stdout = commit_and_deploy

        expect(shell.non_git_commands).to eq([migrate_command])
        expect(stdout).not_to include("still ON")
      end
    end
  end

  describe "#deploy checking GitHub Actions" do
    let(:run_list_command) { ["gh", "run", "list", "--commit", project.head_sha, "--limit", "100", "--json", "workflowName,status,conclusion,url"] }
    let(:commit_command) { ["gh", "api", "repos/{owner}/{repo}/commits/#{project.head_sha}", "--silent"] }

    before do
      set_up_deployed_project
      project.write(".github/workflows/ci.yml", "name: CI\n")
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")
    end

    def workflow_runs(conclusion)
      JSON.generate([{ "workflowName" => "CI", "status" => "completed", "conclusion" => conclusion, "url" => "https://github.com/acme/app/actions/runs/1" }])
    end

    it "deploys when the workflow runs for HEAD passed" do
      shell.on_capture(*run_list_command, stdout: workflow_runs("success"))

      result, _stdout = run_herkko("production", "deploy")

      expect(result).to be(true)
      expect(project.remote_master_sha).to eq(project.head_sha)
    end

    it "does not deploy when a workflow run failed" do
      shell.on_capture(*run_list_command, stdout: workflow_runs("failure"))

      result, stdout = run_herkko("production", "deploy")

      expect(result).to be(false)
      expect(project.remote_master_sha).to eq(@deployed_sha)
      expect(stdout).to include("CI is red")
    end

    it "does not deploy a commit GitHub does not have" do
      shell.on_capture(*commit_command, exitstatus: 1, stderr: "gh: No commit found for SHA: #{project.head_sha} (HTTP 422)\n")

      result, stdout = run_herkko("production", "deploy")

      expect(result).to be(false)
      expect(project.remote_master_sha).to eq(@deployed_sha)
      expect(stdout).to include("is not on GitHub")
    end

    it "asks GitHub about the commit SHA, never a branch name" do
      shell.on_capture(*run_list_command, stdout: workflow_runs("success"))

      run_herkko("production", "deploy")

      expect(shell.non_git_commands).to include(commit_command, run_list_command)
    end
  end

  describe "#deploy in a project without GitHub Actions workflows" do
    before do
      set_up_deployed_project
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")
    end

    it "deploys without asking GitHub, even when gh is not installed" do
      shell.on_capture("gh", "--version", raises: Errno::ENOENT)

      result, stdout = run_herkko("production", "deploy")

      expect(result).to be(true)
      expect(project.remote_master_sha).to eq(project.head_sha)
      expect(stdout).to include("CI not in use for this project")
      expect(shell.non_git_commands).to eq([])
    end
  end

  describe "#changelog" do
    it "lists undeployed commits without pushing" do
      set_up_deployed_project
      project.write("app.rb", "puts 1\n")
      project.commit("Add app")

      _result, stdout = run_herkko("production", "changelog")

      expect(stdout).to include("Add app")
      expect(project.remote_master_sha).to eq(@deployed_sha)
    end
  end

  describe "when the environment has no git remote" do
    before { set_up_deployed_project }

    it "fails the changelog" do
      result, _stdout = run_herkko("staging", "changelog")

      expect(result).to be(false)
    end

    it "fails the deployment and says why" do
      result, stdout = run_herkko("staging", "deploy", "--skip-ci-check")

      expect(result).to be(false)
      expect(stdout).to include("Could not fetch staging")
    end
  end

  describe "when the remote has no master branch yet" do
    before do
      project.write("README.md", "hello\n")
      project.commit("Initial commit")
    end

    it "deploys and assumes migrations are needed" do
      result, stdout = run_herkko("production", "deploy", "--skip-ci-check")

      expect(result).to be(true)
      expect(shell.non_git_commands).to eq([migrate_command, restart_command])
      expect(stdout).to include("Nothing found at production/master")
    end

    it "explains that there is no changelog" do
      _result, stdout = run_herkko("production", "changelog")

      expect(stdout).to include("(Nothing found at production/master, so there is no changelog.)")
    end
  end
end
