package de.arturschwarz.unify

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.playback.ArtworkProvider
import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ArtworkProviderTest {
    @Test
    fun localCoverOpensThroughTheContentResolver() {
        val file = File.createTempFile("cover", ".jpg", AppFiles.folder("LocalArtwork"))
        try {
            val bytes = byteArrayOf(1, 2, 3)
            file.writeBytes(bytes)
            val uri = requireNotNull(ArtworkProvider.uri(listOf(file.toURI().toString())))
            val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
            assertArrayEquals(bytes, resolver.openInputStream(uri)?.use { it.readBytes() })
        } finally {
            file.delete()
        }
    }
}
