require "test_helper"
require_relative "../test_helpers/synthetic_export_restore_exercise"

class SyntheticExportRestoreExerciseTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "guard requires explicit synthetic consent and refuses other environments" do
    assert_raises(SyntheticExportRestoreExercise::Failure) { SyntheticExportRestoreExercise.new }
    previous = ENV["RAILS_ENV"]
    ENV["RAILS_ENV"] = "production"
    assert_raises(SyntheticExportRestoreExercise::Failure) { SyntheticExportRestoreExercise.new(enabled: true) }
  ensure
    ENV["RAILS_ENV"] = previous if previous
  end

  test "real PostgreSQL backup restore invalidation targeted failure and retry preserve business integrity" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    exercise.prepare
    manifest = exercise.backup
    assert_equal 4, manifest[:integrity]["export_files"].size
    assert_equal 5, manifest[:files].size
    assert exercise.restore
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.delete_exports }
    assert_equal 4, exercise.invalidate["invalidated"]
    assert exercise.snapshot_restored["exports"].values.flatten(1).all? { |_, date| date.present? }
    assert_equal 4, exercise.verify_invalidation["denied"]
    lock = File.open(File.join(exercise.root, "restore-deletion.lock"), File::RDWR | File::CREAT, 0o600)
    assert lock.flock(File::LOCK_EX | File::LOCK_NB)
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.delete_exports }
    lock.close
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.delete_exports(fault: "storage") }
    assert_equal 4, exercise.snapshot_restored["exports"].values.sum(&:size)
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.delete_exports(fault: "shared") }
    assert_equal 4, exercise.snapshot_restored["exports"].values.sum(&:size)
    exercise.remove_shared_fixture
    assert_equal 0, exercise.delete_exports["remaining"]
    assert_equal 0, exercise.delete_exports["remaining"]
    result = exercise.verify
    assert_equal "complete", result[:status]
    assert result[:integrity_verified]
    assert_equal 1, result[:retained_files]
    assert_equal 0, exercise.invalidate["invalidated"]
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.prepare }
    exercise.send(:worker, "restored", "alter_retained_fixture")
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.verify }
  ensure
    lock&.close unless lock&.closed?
    exercise&.close
  end

  test "corrupted archive and missing copied file stop before creating a restore database" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    exercise.prepare
    exercise.backup
    archive = File.join(exercise.root, "database.dump")
    original = File.binread(archive)
    File.binwrite(archive, "synthetic corruption")
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    File.binwrite(archive, original)
    relative = exercise.manifest[:files].keys.first
    copied = File.join(exercise.root, "backup-storage", relative)
    File.unlink(copied)
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_empty Dir.children(File.join(exercise.root, "restored-storage"))
  ensure
    exercise&.close
  end

  test "nonempty restored storage is never overwritten" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    exercise.prepare
    exercise.backup
    sentinel = File.join(exercise.root, "restored-storage", "sentinel")
    File.write(sentinel, "synthetic untouched")
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_equal "synthetic untouched", File.read(sentinel)
  ensure
    exercise&.close
  end

  test "invalid PostgreSQL archive stops restoration and does not reuse a partial destination" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    exercise.prepare
    exercise.backup
    archive = File.join(exercise.root, "database.dump")
    File.binwrite(archive, "synthetic invalid archive")
    exercise.manifest[:database_sha256] = Digest::SHA256.file(archive).hexdigest
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.invalidate }
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.delete_exports }
    assert_empty Dir.children(File.join(exercise.root, "restored-storage"))
  ensure
    exercise&.close
  end

  test "symlinked backup objects are refused without changing their owned source files" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    exercise.prepare
    exercise.backup
    relative = exercise.manifest[:files].keys.first
    source = File.join(exercise.root, "source-storage", relative)
    copied = File.join(exercise.root, "backup-storage", relative)
    digest = Digest::SHA256.file(source).hexdigest
    File.unlink(copied)
    File.symlink(source, copied)
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.restore }
    assert_equal digest, Digest::SHA256.file(source).hexdigest
  ensure
    exercise&.close
  end

  test "lost root ownership stops operations and cleanup until the synthetic owner is restored" do
    exercise = SyntheticExportRestoreExercise.new(enabled: true)
    marker = File.join(exercise.root, "owner")
    token = File.read(marker)
    File.write(marker, "synthetic wrong owner")
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.prepare }
    assert_raises(SyntheticExportRestoreExercise::Failure) { exercise.close }
    assert_equal "synthetic wrong owner", File.read(marker)
    assert_equal [ "exercise.lock", "owner" ], Dir.children(exercise.root).sort
  ensure
    File.write(marker, token) if token
    exercise&.close
  end
end
