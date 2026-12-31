package io.github.alexeymatjuk.riveassets;

import org.gradle.api.GradleException;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.zip.ZipFile;
import java.util.Set;
import java.util.HashSet;

/** Extract only the expected bounded binary, never arbitrary archive paths. */
final class HostArchive {
    static final long MAX_EXECUTABLE_BYTES = 128L * 1024 * 1024;

    static File unpack(File file, File outputDirectory, boolean linux) throws IOException {
        return unpack(file, outputDirectory, linux, MAX_EXECUTABLE_BYTES);
    }

    static File unpack(File file, File outputDirectory, boolean linux, long limit) throws IOException {
        var directory = outputDirectory.toPath();
        Files.createDirectories(directory);
        var destination = directory.resolve("rive-catalog");
        try (ZipFile archive = new ZipFile(file)) {
            // The version-matched host archive has the exact licensed layout.
            var expected = linux
                ? Set.of("rive-catalog", "LICENSE", "LICENSE.Rive", "LICENSE.StaticSDK")
                : Set.of("rive-catalog", "LICENSE", "LICENSE.Rive");
            var seen = new HashSet<String>();
            if (archive.size() != expected.size()) {
                throw new GradleException("Invalid rive-catalog host archive entries");
            }
            var entries = archive.entries();
            while (entries.hasMoreElements()) {
                var candidate = entries.nextElement();
                if (candidate.isDirectory() || !expected.contains(candidate.getName()) || !seen.add(candidate.getName())) {
                    throw new GradleException("Invalid rive-catalog host archive entry: " + candidate.getName());
                }
                long noticeLimit = candidate.getName().equals("LICENSE.StaticSDK") ? 256L * 1024 : 64L * 1024;
                if (!candidate.getName().equals("rive-catalog") &&
                    (candidate.getSize() <= 0 || candidate.getSize() > noticeLimit)) {
                    throw new GradleException("Invalid rive-catalog license size");
                }
            }
            if (!seen.equals(expected)) throw new GradleException("Missing rive-catalog executable or license notice");
            var entry = archive.getEntry("rive-catalog");
            long size = entry.getSize();
            if (size <= 0 || size > limit) throw new GradleException("Invalid rive-catalog executable size");
            var staging = Files.createTempFile(directory, "rive-catalog", ".tmp");
            try {
                long total = 0;
                try (var input = archive.getInputStream(entry); var output = Files.newOutputStream(staging)) {
                    byte[] buffer = new byte[64 * 1024];
                    int read;
                    while ((read = input.read(buffer)) != -1) {
                        total += read;
                        if (total > size || total > limit) throw new GradleException("rive-catalog archive exceeds its declared size");
                        output.write(buffer, 0, read);
                    }
                }
                if (total != size) throw new GradleException("Truncated rive-catalog executable");
                installExecutable(staging, destination);
            } finally {
                Files.deleteIfExists(staging);
            }
        }
        return destination.toFile();
    }

    // A concurrent native process launch in the Gradle daemon can inherit a
    // writable descriptor to the staging inode. Closing it in our thread and
    // renaming that inode does not release the child's descriptor (Linux then
    // rejects exec with ETXTBSY). Only the short-lived copy child writes the
    // executable inode, so the daemon cannot leak a writable descriptor to it.
    static void installExecutable(Path staging, Path destination) throws IOException {
        var privateDirectory = Files.createTempDirectory(destination.getParent(), "rive-exec-");
        var executable = privateDirectory.resolve("rive-catalog");
        try {
            var copy = new ProcessBuilder("/bin/cp", staging.toAbsolutePath().toString(),
                executable.toAbsolutePath().toString()).redirectErrorStream(true).start();
            try {
                byte[] diagnostic;
                try (var input = copy.getInputStream()) {
                    diagnostic = input.readAllBytes();
                }
                int status = copy.waitFor();
                if (status != 0) {
                    throw new GradleException("Could not copy rive-catalog executable (exit " + status
                        + "): " + new String(diagnostic, StandardCharsets.UTF_8).trim());
                }
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException("Interrupted copying rive-catalog executable", error);
            } finally {
                if (copy.isAlive()) {
                    copy.destroyForcibly();
                    copy.onExit().join();
                }
            }
            if (Files.mismatch(staging, executable) != -1) {
                throw new GradleException("Copied rive-catalog differs from the validated archive executable");
            }
            if (!executable.toFile().setExecutable(true, true)) {
                throw new GradleException("Could not set executable permission for " + destination);
            }
            Files.move(executable, destination, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(executable);
            Files.deleteIfExists(privateDirectory);
        }
    }
}
