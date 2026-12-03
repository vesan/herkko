require "fileutils"
require "open3"
require "tmpdir"

# A throwaway git project whose `production` remote is a local bare
# repository, so specs exercise real git fetch, push, diff and log.
# The helper's own git commands ignore the developer's global git config
# (commit signing, hooks), so specs behave the same on every machine.
class GitProject
  GIT_ENV = {
    "GIT_CONFIG_GLOBAL" => File::NULL,
    "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_AUTHOR_NAME" => "Spec Author",
    "GIT_AUTHOR_EMAIL" => "spec@example.com",
    "GIT_COMMITTER_NAME" => "Spec Author",
    "GIT_COMMITTER_EMAIL" => "spec@example.com"
  }.freeze

  attr_reader :path, :remote_path

  def initialize(remote_name: "production")
    @root = Dir.mktmpdir("herkko-spec")
    @path = File.join(@root, "project")
    @remote_path = File.join(@root, "#{remote_name}.git")
    @remote_name = remote_name
    git_in(@root, "init", "--quiet", "--bare", @remote_path)
    git_in(@root, "init", "--quiet", "--initial-branch=main", @path)
    git("remote", "add", remote_name, @remote_path)
  end

  def write(relative_path, contents)
    full_path = File.join(path, relative_path)
    FileUtils.mkdir_p(File.dirname(full_path))
    File.write(full_path, contents)
  end

  def commit(message)
    git("add", "--all")
    git("commit", "--quiet", "--allow-empty", "-m", message)
  end

  # Simulates an earlier deployment: the remote's master becomes the
  # current HEAD and the remote-tracking ref is updated.
  def mark_head_as_deployed
    git("push", "--quiet", @remote_name, "HEAD:master")
    git("fetch", "--quiet", @remote_name)
  end

  # Makes the bare remote refuse every push, like Heroku rejecting a build.
  def reject_pushes
    hook = File.join(remote_path, "hooks", "pre-receive")
    File.write(hook, "#!/bin/sh\necho 'rejected by spec' >&2\nexit 1\n")
    File.chmod(0o755, hook)
  end

  def head_sha
    git("rev-parse", "HEAD").strip
  end

  # nil when the remote has no master branch yet.
  def remote_master_sha
    stdout, _stderr, status = Open3.capture3(GIT_ENV, "git", "--git-dir", remote_path, "rev-parse", "--verify", "--quiet", "master")
    stdout.strip if status.success?
  end

  def cleanup
    FileUtils.remove_entry(@root)
  end

  private

  def git(*args)
    git_in(path, *args)
  end

  def git_in(directory, *args)
    stdout, stderr, status = Open3.capture3(GIT_ENV, "git", *args, chdir: directory)
    raise "git #{args.join(" ")} failed: #{stderr}" unless status.success?

    stdout
  end
end
