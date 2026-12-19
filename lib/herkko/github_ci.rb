require "json"

module Herkko
  # Checks the GitHub Actions workflow runs for one commit through the gh CLI.
  #
  # It reads each workflow run's overall conclusion, not individual jobs or
  # check runs: a job marked continue-on-error shows as a failed check run
  # while its workflow run succeeds, and projects use that on purpose (for
  # example a non-blocking bundle-audit job).
  class GithubCi
    PASSING_CONCLUSIONS = ["success", "neutral", "skipped"].freeze

    def initialize(shell)
      @shell = shell
    end

    def status_for(sha)
      return :not_used unless workflows_in_commit?(sha)

      unless gh_installed?
        Herkko.info "GitHub CLI is not installed, run: brew install gh && gh auth login"
        return :unknown
      end

      _stdout, stderr, status = @shell.capture("gh", "api", "repos/{owner}/{repo}/commits/#{sha}", "--silent")
      if !status.success? && stderr.include?("No commit found")
        return :not_pushed
      elsif !status.success?
        Herkko.info "There was an error with checking GitHub: #{stderr.strip}"
        return :unknown
      end

      stdout, stderr, status = @shell.capture(
        "gh", "run", "list",
        "--commit", sha,
        "--limit", "100",
        "--json", "workflowName,status,conclusion,url"
      )
      unless status.success?
        Herkko.info "There was an error with checking GitHub: #{stderr.strip}"
        return :unknown
      end

      runs_to_code(JSON.parse(stdout))
    end

    private

    def gh_installed?
      @shell.capture("gh", "--version")[2].success?
    rescue Errno::ENOENT
      false
    end

    def runs_to_code(runs)
      failed = runs.select do |run|
        run["status"] == "completed" && !PASSING_CONCLUSIONS.include?(run["conclusion"])
      end
      unfinished = runs.reject { |run| run["status"] == "completed" }

      if failed.any?
        failed.each { |run| Herkko.info "#{run["workflowName"]}: #{run["conclusion"]} #{run["url"]}" }
        :red
      elsif unfinished.any? { |run| run["status"] == "in_progress" }
        :yellow
      elsif unfinished.any?
        :queued
      elsif runs.empty?
        Herkko.info "No CI runs for this commit yet."
        :queued
      else
        :green
      end
    end

    # Reads the workflow files from the commit being deployed, not from
    # disk, so the answer doesn't depend on the directory herkko runs in or
    # on uncommitted files. When git can't answer, herkko assumes workflows
    # exist and asks GitHub: a needless check is harmless, a skipped one is not.
    def workflows_in_commit?(sha)
      files, _stderr, status = @shell.capture(
        "git", "ls-tree", "-r", "--name-only", "--full-tree", sha, "--", ".github/workflows"
      )
      return true unless status.success?

      files.split("\n").any? { |file| file.end_with?(".yml", ".yaml") }
    end
  end
end
