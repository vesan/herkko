require "open3"
require "rbconfig"

RSpec.describe "exe/herkko" do
  EXE = File.expand_path("../../exe/herkko", __dir__)

  let(:project) { GitProject.new }

  after { project.cleanup }

  def herkko(*args)
    Open3.capture3(RbConfig.ruby, EXE, *args, chdir: project.path)
  end

  def set_up_deployed_project_with_new_commit
    project.write("README.md", "hello\n")
    project.commit("Initial commit")
    project.mark_head_as_deployed
    project.write("app.rb", "puts 1\n")
    project.commit("Add app")
  end

  it "prints the version" do
    stdout, _stderr, status = herkko("--version")

    expect(stdout).to eq("Herkko 0.0.21\n")
    expect(status.exitstatus).to eq(0)
  end

  it "prints the usage for help" do
    stdout, _stderr, status = herkko("help")

    expect(stdout).to include("## Commands")
    expect(status.exitstatus).to eq(0)
  end

  it "exits 1 without arguments" do
    _stdout, _stderr, status = herkko

    expect(status.exitstatus).to eq(1)
  end

  it "exits 1 when the push is rejected" do
    set_up_deployed_project_with_new_commit
    project.reject_pushes

    _stdout, _stderr, status = herkko("production", "deploy", "--skip-ci-check")

    expect(status.exitstatus).to eq(1)
  end

  it "exits 0 when the deployment succeeds" do
    set_up_deployed_project_with_new_commit

    _stdout, _stderr, status = herkko("production", "deploy", "--skip-ci-check")

    expect(status.exitstatus).to eq(0)
  end

  it "prints the changelog of undeployed commits" do
    set_up_deployed_project_with_new_commit

    stdout, _stderr, _status = herkko("production", "changelog")

    expect(stdout).to include("Add app")
  end

  it "deploys HEAD without calling heroku when no migrations changed" do
    set_up_deployed_project_with_new_commit

    stdout, _stderr, _status = herkko("production", "deploy", "--skip-ci-check")

    expect(project.remote_master_sha).to eq(project.head_sha)
    expect(stdout).to include("No need to migrate.")
  end
end
