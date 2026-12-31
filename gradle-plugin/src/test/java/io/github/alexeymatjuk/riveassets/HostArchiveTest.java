package io.github.alexeymatjuk.riveassets;

import org.gradle.api.GradleException;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.Assert.*;

public class HostArchiveTest {
    @Rule public TemporaryFolder tmp = new TemporaryFolder();

    @Test public void extractsOnlyExecutable() throws IOException {
        byte[] expected = new byte[]{1,2,3};
        File zip = archive(valid(expected));
        File result = HostArchive.unpack(zip, tmp.newFolder("out"), false);
        assertEquals("rive-catalog", result.getName());
        assertTrue(result.canExecute());
        assertArrayEquals(expected, Files.readAllBytes(result.toPath()));
        assertFalse(new File(result.getParentFile(), "LICENSE.Rive").exists());
    }

    @Test public void installsFreshExecutableInodeEvenWhenStagingWriterRemainsOpen() throws Exception {
        // Linux refuses exec while any process holds a writable descriptor to
        // the inode. Deliberately retain one here: no scheduling-dependent race.
        File out = tmp.newFolder("held-writer");
        Path staging = tmp.newFile("staging-binary").toPath();
        Path destination = out.toPath().resolve("rive-catalog");
        byte[] binary = Files.readAllBytes(Path.of("/bin/true"));
        try (var writer = Files.newOutputStream(staging)) {
            writer.write(binary);
            writer.flush();
            assertTrue(staging.toFile().setExecutable(true, true));
            if (System.getProperty("os.name").equals("Linux")) {
                IOException busy = assertThrows(IOException.class,
                    () -> new ProcessBuilder(staging.toString()).start());
                assertTrue(busy.getMessage(), busy.getMessage().contains("error=26")
                    || busy.getMessage().contains("Text file busy"));
            }
            HostArchive.installExecutable(staging, destination);
            assertArrayEquals(binary, Files.readAllBytes(destination));
            assertTrue(destination.toFile().canExecute());
            assertEquals(0, new ProcessBuilder(destination.toString()).start().waitFor());
            assertArrayEquals(new String[]{"rive-catalog"}, out.list());
        }
    }

    @Test public void failedCopyDoesNotReplaceExistingExecutableOrLeakTemporaryDirectory() throws IOException {
        File out = tmp.newFolder("copy-failure");
        Path destination = out.toPath().resolve("rive-catalog");
        byte[] original = {1, 2, 3};
        Files.write(destination, original);
        Path missing = out.toPath().resolve("missing-validated-staging");
        GradleException error = assertThrows(GradleException.class,
            () -> HostArchive.installExecutable(missing, destination));
        assertTrue(error.getMessage().contains("Could not copy rive-catalog executable (exit"));
        assertArrayEquals(original, Files.readAllBytes(destination));
        assertArrayEquals(new String[]{"rive-catalog"}, out.list());
    }

    @Test public void acceptsArchiveWithAllLicenseNotices() throws IOException {
        byte[] expected = new byte[]{1,2,3};
        File zip = archive(Map.of("rive-catalog", expected, "LICENSE", new byte[]{2}, "LICENSE.Rive", new byte[]{3}));
        File result = HostArchive.unpack(zip, tmp.newFolder("new-out"), false);
        assertTrue(result.canExecute());
        assertArrayEquals(expected, Files.readAllBytes(result.toPath()));
        assertFalse(new File(result.getParentFile(), "LICENSE").exists());
        assertFalse(new File(result.getParentFile(), "LICENSE.Rive").exists());
    }

    @Test public void linuxRequiresStaticSDKNotice() throws IOException {
        byte[] binary = new byte[]{1,2,3};
        File out = tmp.newFolder("linux-out");
        Map<String, byte[]> mac = Map.of("rive-catalog", binary, "LICENSE", new byte[]{1}, "LICENSE.Rive", new byte[]{3});
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(mac), out, true));
        // A static SDK notice may exceed the ordinary notice limit.
        Map<String, byte[]> linux = new java.util.HashMap<>(mac);
        linux.put("LICENSE.StaticSDK", new byte[125 * 1024]);
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(linux), out, false));
        assertArrayEquals(binary, Files.readAllBytes(HostArchive.unpack(archive(linux), out, true).toPath()));
        assertFalse(new File(out, "LICENSE.StaticSDK").exists());
        linux.put("LICENSE.StaticSDK", new byte[256 * 1024 + 1]);
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(linux), out, true));
        linux.put("LICENSE.StaticSDK", new byte[0]);
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(linux), out, true));
        linux.put("LICENSE.StaticSDK", new byte[]{1});
        linux.remove("LICENSE.Rive");
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(linux), out, true));
    }

    @Test public void rejectsTwoEntryArchiveOnBothHosts() throws IOException {
        File oldArchive = archive(Map.of("rive-catalog", new byte[]{1}, "LICENSE", new byte[]{1}));
        File out = tmp.newFolder("out");
        assertThrows(GradleException.class, () -> HostArchive.unpack(oldArchive, out, false));
        assertThrows(GradleException.class, () -> HostArchive.unpack(oldArchive, out, true));
        var extra = new java.util.HashMap<>(valid(new byte[]{1}));
        extra.put("LICENSE.Unrelated", new byte[]{1});
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(extra), out, false));
        assertFalse(new File(out, "rive-catalog").exists());
    }

    @Test public void rejectsTraversalExtraEntriesAndOversize() throws IOException {
        File out = tmp.newFolder("out");
        var traversal = new java.util.HashMap<>(valid(new byte[]{1}));
        traversal.remove("rive-catalog");
        traversal.put("../rive-catalog", new byte[]{1});
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(traversal), out, false));
        assertFalse(new File(out, "rive-catalog").exists());
        var directory = new java.util.HashMap<>(valid(new byte[]{1}));
        directory.remove("LICENSE.Rive");
        directory.put("folder/", new byte[0]);
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(directory), out, false));
        directory.put("LICENSE.Rive", new byte[]{1});
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(directory), out, false));
        assertThrows(GradleException.class, () ->
            HostArchive.unpack(archive(valid(new byte[]{1,2,3,4})), out, false, 3));
        assertThrows(GradleException.class, () ->
            HostArchive.unpack(archive(Map.of("rive-catalog", new byte[]{1})), out, false));
        var oversizedNotice = new java.util.HashMap<>(valid(new byte[]{1}));
        oversizedNotice.put("LICENSE.Rive", new byte[65537]);
        assertThrows(GradleException.class, () -> HostArchive.unpack(archive(oversizedNotice), out, false));
        for (String notice : new String[]{"LICENSE", "LICENSE.Rive"}) {
            for (int size : new int[]{0, 65537}) {
                var invalidNotice = new java.util.HashMap<>(valid(new byte[]{1}));
                invalidNotice.put(notice, new byte[size]);
                assertThrows(GradleException.class, () -> HostArchive.unpack(archive(invalidNotice), out, false));
            }
            var missingNotice = new java.util.HashMap<>(valid(new byte[]{1}));
            missingNotice.remove(notice);
            assertThrows(GradleException.class, () -> HostArchive.unpack(archive(missingNotice), out, false));
        }
        assertFalse(new File(out, "rive-catalog").exists());
    }

    private static Map<String,byte[]> valid(byte[] binary) {
        return Map.of("rive-catalog", binary, "LICENSE", new byte[]{1}, "LICENSE.Rive", new byte[]{3});
    }

    private File archive(Map<String,byte[]> entries) throws IOException {
        File zip = tmp.newFile();
        try (var output = new ZipOutputStream(Files.newOutputStream(zip.toPath()))) {
            for (var entry : entries.entrySet()) {
                output.putNextEntry(new ZipEntry(entry.getKey()));
                output.write(entry.getValue());
                output.closeEntry();
            }
        }
        return zip;
    }
}
