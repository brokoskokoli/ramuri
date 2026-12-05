package io.github.brokoskokoli.ramuri

import androidx.health.connect.client.records.ExerciseCompletionGoal
import androidx.health.connect.client.records.ExercisePerformanceTarget
import androidx.health.connect.client.records.ExerciseSegment
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.HeartRateVariabilityRmssdRecord
import androidx.health.connect.client.records.PlannedExerciseBlock
import androidx.health.connect.client.records.PlannedExerciseSessionRecord
import androidx.health.connect.client.records.PlannedExerciseStep
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.Vo2MaxRecord
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.records.metadata.Metadata
import androidx.health.connect.client.units.Mass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

/** Abbildung Record -> Kanal-Map mit gebauten Records (synthetische Werte, jedes Feld mit eigenem Wert). */
class HealthChannelMapTest {
    // Der Konstruktor von Metadata ist für Kotlin nicht sichtbar (1.1.0 wie 1.2.0-alpha03; die Fabrikmethoden wie
    // Metadata.manualEntry() setzen keine DataOrigin); im Bytecode ist er öffentlich. Der Test baut ihn per Reflexion.
    private fun meta(id: String): Metadata =
        Metadata::class.java.getConstructor(
            Int::class.javaPrimitiveType, String::class.java, DataOrigin::class.java, Instant::class.java,
            String::class.java, Long::class.javaPrimitiveType, androidx.health.connect.client.records.metadata.Device::class.java,
        ).newInstance(Metadata.RECORDING_METHOD_UNKNOWN, id, DataOrigin("com.example.source"), Instant.EPOCH, null, 0L, null)

    private val start = Instant.ofEpochMilli(1_700_000_000_000L)
    private val end = Instant.ofEpochMilli(1_700_000_600_000L)
    private val offset = ZoneOffset.ofHours(2)

    private fun common(m: Map<String, Any?>, id: String) {
        assertEquals(id, m["id"])
        assertEquals("com.example.source", m["origin"])
    }

    @Test fun exercise() {
        val m = toChannelMap(ExerciseSessionRecord(start, offset, end, offset, meta("e1"), ExerciseSessionRecord.EXERCISE_TYPE_RUNNING))
        common(m, "e1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(1_700_000_600_000L, m["endMs"])
        assertEquals(7200L, m["offsetSeconds"])
        assertEquals(ExerciseSessionRecord.EXERCISE_TYPE_RUNNING.toLong(), m["exerciseType"])
    }

    @Test fun exerciseWithTitleNotesRpeAndSegments() {
        val t = 1_700_000_000_000L
        fun at(s: Long) = Instant.ofEpochMilli(t + s * 1000)
        val segments = listOf(
            ExerciseSegment(at(0), at(60), ExerciseSegment.EXERCISE_SEGMENT_TYPE_SQUAT, 12, Mass.kilograms(20.0), 0, 9f),
            ExerciseSegment(at(60), at(120), ExerciseSegment.EXERCISE_SEGMENT_TYPE_REST),
            ExerciseSegment(at(120), at(180), ExerciseSegment.EXERCISE_SEGMENT_TYPE_PULL_UP, 5),
        )
        val r = ExerciseSessionRecord(
            start, offset, end, offset, meta("e2"), ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING,
            "Titel A", "Notiz B", segments, emptyList(), null as androidx.health.connect.client.records.ExerciseRoute?,
            null, 7.5f,
        )
        val m = toChannelMap(r)
        common(m, "e2")
        assertEquals(70L, m["exerciseType"])
        assertEquals("Titel A", m["title"])
        assertEquals("Notiz B", m["notes"])
        assertEquals(7.5, m["rpe"])
        assertEquals(
            listOf(
                listOf(t, t + 60_000L, 51L, 12L, 0L, 20.0, 9.0),
                listOf(t + 60_000L, t + 120_000L, 44L, 0L, null, null, null),
                listOf(t + 120_000L, t + 180_000L, 42L, 5L, null, null, null),
            ),
            m["segments"],
        )
    }

    @Test fun exerciseWithoutNewFieldsKeepsOldKeys() {
        val m = toChannelMap(ExerciseSessionRecord(start, offset, end, offset, meta("e3"), ExerciseSessionRecord.EXERCISE_TYPE_RUNNING))
        assertEquals(
            mapOf(
                "id" to "e3",
                "origin" to "com.example.source",
                "startMs" to 1_700_000_000_000L,
                "endMs" to 1_700_000_600_000L,
                "offsetSeconds" to 7200L,
                "exerciseType" to ExerciseSessionRecord.EXERCISE_TYPE_RUNNING.toLong(),
                "title" to null,
                "notes" to null,
                "rpe" to null,
                "segments" to emptyList<Any?>(),
            ),
            m,
        )
    }

    @Test fun exerciseLimitsTitleNotesAndSegments() {
        val t = 1_700_000_000_000L
        val segments = (0 until 501).map {
            ExerciseSegment(Instant.ofEpochMilli(t + it * 1000L), Instant.ofEpochMilli(t + it * 1000L + 500), ExerciseSegment.EXERCISE_SEGMENT_TYPE_SQUAT, it)
        }
        val r = ExerciseSessionRecord(
            Instant.ofEpochMilli(t), offset, Instant.ofEpochMilli(t + 501_000L), offset, meta("e4"),
            ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING, "t".repeat(201), "n".repeat(2001), segments,
        )
        val m = toChannelMap(r)
        assertEquals("t".repeat(200), m["title"])
        assertEquals("n".repeat(2000), m["notes"])
        val out = m["segments"] as List<*>
        assertEquals(500, out.size)
        // Die ersten 500 in der Reihenfolge von Health Connect: Wiederholungen 0 bis 499.
        assertEquals((0L until 500L).toList(), out.map { (it as List<*>)[3] })
    }

    @Test fun exerciseAtLimitsStaysUnchanged() {
        val r = ExerciseSessionRecord(
            start, offset, end, offset, meta("e5"), ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING,
            "t".repeat(200), "n".repeat(2000),
        )
        val m = toChannelMap(r)
        assertEquals("t".repeat(200), m["title"])
        assertEquals("n".repeat(2000), m["notes"])
    }

    // Der Konstruktor mit `hasExplicitTime` und `completedExerciseSessionId` ist für Kotlin nicht sichtbar (wie bei
    // Metadata); im Bytecode ist er öffentlich. Der Test baut ihn per Reflexion.
    private fun planned(
        id: String, hasExplicitTime: Boolean, completedId: String?, blocks: List<PlannedExerciseBlock>, notes: String?,
    ): PlannedExerciseSessionRecord =
        PlannedExerciseSessionRecord::class.java.getConstructor(
            Instant::class.java, ZoneOffset::class.java, Instant::class.java, ZoneOffset::class.java, Metadata::class.java,
            Boolean::class.javaPrimitiveType, Int::class.javaPrimitiveType, String::class.java, List::class.java,
            String::class.java, String::class.java,
        ).newInstance(
            start, offset, end, offset, meta(id), hasExplicitTime, ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING,
            completedId, blocks, "Titel P", notes,
        )

    private fun step(type: Int, vararg targets: ExercisePerformanceTarget) = PlannedExerciseStep(
        type, PlannedExerciseStep.EXERCISE_PHASE_ACTIVE, ExerciseCompletionGoal.RepetitionsGoal(10), targets.toList(),
    )

    @Test fun plannedExerciseWithDateOnlyTwoBlocksStepsNotesAndCompletedSession() {
        val blocks = listOf(
            PlannedExerciseBlock(
                3,
                listOf(
                    step(
                        ExerciseSegment.EXERCISE_SEGMENT_TYPE_SQUAT,
                        ExercisePerformanceTarget.WeightTarget(Mass.kilograms(40.0)),
                        ExercisePerformanceTarget.RateOfPerceivedExertionTarget(7),
                    ),
                    step(ExerciseSegment.EXERCISE_SEGMENT_TYPE_REST),
                ),
            ),
            PlannedExerciseBlock(1, listOf(step(ExerciseSegment.EXERCISE_SEGMENT_TYPE_PULL_UP))),
        )
        val m = toChannelMap(planned("p1", false, "e9", blocks, "[strength:legs:moderate]"))
        assertEquals(
            mapOf(
                "id" to "p1",
                "origin" to "com.example.source",
                "startMs" to 1_700_000_000_000L,
                "endMs" to 1_700_000_600_000L,
                "offsetSeconds" to 7200L,
                "exerciseType" to 70L,
                "notes" to "[strength:legs:moderate]",
                "hasExplicitTime" to false,
                "completedId" to "e9",
                "steps" to listOf(listOf(51L, 7L), listOf(44L, null), listOf(42L, null)),
            ),
            m,
        )
    }

    @Test fun plannedExerciseWithTimeWithoutLinkNotesOrSteps() {
        val m = toChannelMap(planned("p2", true, null, emptyList(), null))
        assertEquals(true, m["hasExplicitTime"])
        assertEquals(null, m["completedId"])
        assertEquals(null, m["notes"])
        assertEquals(emptyList<Any?>(), m["steps"])
        assertEquals(false, m.containsKey("title"))
    }

    @Test fun plannedExerciseLimitsNotesAndSteps() {
        val many = (0 until 501).map { step(ExerciseSegment.EXERCISE_SEGMENT_TYPE_SQUAT, ExercisePerformanceTarget.RateOfPerceivedExertionTarget(it % 11)) }
        val m = toChannelMap(
            planned("p3", true, null, listOf(PlannedExerciseBlock(1, many.take(300)), PlannedExerciseBlock(1, many.drop(300))), "n".repeat(2001)),
        )
        assertEquals("n".repeat(2000), m["notes"])
        val steps = m["steps"] as List<*>
        assertEquals(500, steps.size)
        // Die ersten 500 in Reihenfolge über beide Blöcke.
        assertEquals((0L until 500L).map { it % 11 }, steps.map { (it as List<*>)[1] })
    }

    @Test fun heartRateSamples() {
        val s1 = HeartRateRecord.Sample(start.plusSeconds(1), 61L)
        val s2 = HeartRateRecord.Sample(start.plusSeconds(2), 62L)
        val m = toChannelMap(HeartRateRecord(start, null, end, null, listOf(s1, s2), meta("h1")))
        common(m, "h1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(1_700_000_600_000L, m["endMs"])
        assertEquals(null, m["offsetSeconds"])
        assertEquals("bpm", m["unit"])
        assertEquals(listOf(listOf(1_700_000_001_000L, 61L), listOf(1_700_000_002_000L, 62L)), m["samples"])
    }

    @Test fun restingHeartRate() {
        val m = toChannelMap(RestingHeartRateRecord(start, offset, 52L, meta("r1")))
        common(m, "r1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(1_700_000_000_000L, m["endMs"])
        assertEquals(7200L, m["offsetSeconds"])
        assertEquals(52.0, m["value"])
        assertEquals("bpm", m["unit"])
    }

    @Test fun hrvRmssd() {
        val m = toChannelMap(HeartRateVariabilityRmssdRecord(start, offset, 43.5, meta("v1")))
        common(m, "v1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(43.5, m["value"])
        assertEquals("ms", m["unit"])
    }

    @Test fun sleepWithStages() {
        val stages = listOf(
            SleepSessionRecord.Stage(start, start.plusSeconds(100), SleepSessionRecord.STAGE_TYPE_LIGHT),
            SleepSessionRecord.Stage(start.plusSeconds(100), end, SleepSessionRecord.STAGE_TYPE_DEEP),
        )
        val m = toChannelMap(SleepSessionRecord(start, offset, end, offset, meta("s1"), null, null, stages))
        common(m, "s1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(1_700_000_600_000L, m["endMs"])
        assertEquals(7200L, m["offsetSeconds"])
        assertEquals(
            listOf(
                listOf(1_700_000_000_000L, 1_700_000_100_000L, SleepSessionRecord.STAGE_TYPE_LIGHT.toLong()),
                listOf(1_700_000_100_000L, 1_700_000_600_000L, SleepSessionRecord.STAGE_TYPE_DEEP.toLong()),
            ),
            m["stages"],
        )
    }

    @Test fun vo2Max() {
        val m = toChannelMap(Vo2MaxRecord(start, offset, meta("m1"), 47.25, Vo2MaxRecord.MEASUREMENT_METHOD_COOPER_TEST))
        common(m, "m1")
        assertEquals(1_700_000_000_000L, m["startMs"])
        assertEquals(47.25, m["value"])
        assertEquals("ml/min/kg", m["unit"])
        assertEquals(Vo2MaxRecord.MEASUREMENT_METHOD_COOPER_TEST.toLong(), m["method"])
    }

    @Test fun unsupportedRecordIsAProgrammingError() {
        val r = androidx.health.connect.client.records.StepsRecord(start, null, end, null, 5L, meta("x"))
        assertThrows(IllegalArgumentException::class.java) { toChannelMap(r) }
    }
}
