#!/bin/bash
set -e

mkdir -p app/src/main/java/com/example/boiler/bt
mkdir -p app/src/main/java/com/example/boiler/data
mkdir -p app/src/main/java/com/example/boiler/ui/theme
mkdir -p app/src/main/java/com/example/boiler/ui/components
mkdir -p app/src/main/java/com/example/boiler/ui/screens
mkdir -p app/src/main/java/com/example/boiler/vm
mkdir -p app/src/main/res/values

cat <<'EOF' > settings.gradle.kts
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}
rootProject.name = "boiler"
include(":app")
EOF

cat <<'EOF' > build.gradle.kts
plugins {
    id("com.android.application") version "8.5.2" apply false
    id("org.jetbrains.kotlin.android") version "2.0.20" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.20" apply false
}
EOF

cat <<'EOF' > gradle.properties
org.gradle.jvmargs=-Xmx2048m -Dfile.encoding=UTF-8
android.useAndroidX=true
kotlin.code.style=official
android.nonTransitiveRClass=true
EOF

cat <<'EOF' > app/build.gradle.kts
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "com.example.boiler"
    compileSdk = 34
    defaultConfig {
        applicationId = "com.example.boiler"
        minSdk = 24
        targetSdk = 34
        versionCode = 1
        versionName = "1.0.2"
    }
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.0")
    implementation(platform("androidx.compose:compose-bom:2024.06.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.2")
    implementation("androidx.navigation:navigation-compose:2.7.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
}
EOF

cat <<'EOF' > app/src/main/AndroidManifest.xml
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30"/>
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30"/>
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN"/>
    <application
        android:label="Котёл · Инженер"
        android:theme="@style/Theme.Boiler">
        <activity
            android:name=".MainActivity"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
EOF

cat <<'EOF' > app/src/main/res/values/themes.xml
<resources>
    <style name="Theme.Boiler" parent="android:Theme.Material.NoActionBar">
        <item name="android:statusBarColor">#15181C</item>
        <item name="android:navigationBarColor">#15181C</item>
        <item name="android:windowBackground">#15181C</item>
    </style>
</resources>
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/bt/Protocol.kt
package com.example.boiler.bt

object Protocol {
    fun getStatus() = "GET STATUS\n"
    fun getParam(id: Int) = "GET PARAM $id\n"
    fun setParam(id: Int, value: Float) = "SET PARAM $id $value\n"
    fun openWater() = "OPEN WATER\n"
    fun closeWater() = "CLOSE WATER\n"
    fun stop() = "STOP\n"
    fun reset() = "RESET\n"
    fun getLog(date: String) = "GET LOG $date\n"

    fun parseStatus(line: String): Map<String, String> {
        val result = mutableMapOf<String, String>()
        line.trim().split(";").forEach { part ->
            val kv = part.split("=", limit = 2)
            if (kv.size == 2) result[kv[0].trim()] = kv[1].trim()
        }
        return result
    }

    fun parseParam(line: String): Pair<Int, Float>? {
        val parts = line.trim().split(";")
        if (parts.size < 2 || parts[0] != "OK") return null
        val kv = parts[1].split("=", limit = 2)
        if (kv.size != 2) return null
        return kv[0].toIntOrNull()?.let { id ->
            kv[1].toFloatOrNull()?.let { v -> id to v }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/bt/BtService.kt
package com.example.boiler.bt

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothSocket
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.util.UUID

class BtService {
    private val sppUuid: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private var socket: BluetoothSocket? = null
    private var reader: BufferedReader? = null
    private var writer: OutputStreamWriter? = null
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private val _connected = MutableStateFlow(false)
    val connected: StateFlow<Boolean> = _connected

    private val _status = MutableStateFlow<Map<String, String>>(emptyMap())
    val status: StateFlow<Map<String, String>> = _status

    private val _param = MutableStateFlow<Pair<Int, Float>?>(null)
    val param: StateFlow<Pair<Int, Float>?> = _param

    private val _logLines = MutableStateFlow<List<String>>(emptyList())
    val logLines: StateFlow<List<String>> = _logLines

    @SuppressLint("MissingPermission")
    fun connect(address: String) {
        scope.launch {
            try {
                val adapter = BluetoothAdapter.getDefaultAdapter() ?: return@launch
                val device = adapter.getRemoteDevice(address)
                socket = device.createRfcommSocketToServiceRecord(sppUuid)
                socket?.connect()
                reader = BufferedReader(InputStreamReader(socket!!.inputStream))
                writer = OutputStreamWriter(socket!!.outputStream)
                _connected.value = true
                readLoop()
            } catch (e: Exception) {
                _connected.value = false
            }
        }
    }

    private suspend fun readLoop() = withContext(Dispatchers.IO) {
        try {
            while (isActive && _connected.value) {
                val line = reader?.readLine() ?: break
                handleLine(line)
            }
        } catch (_: Exception) {
        } finally {
            _connected.value = false
        }
    }

    private fun handleLine(line: String) {
        when {
            line.startsWith("MODE=") -> _status.value = Protocol.parseStatus(line)
            line.startsWith("OK;") -> Protocol.parseParam(line)?.let { _param.value = it }
            line == "LOG_START" -> _logLines.value = emptyList()
            line == "LOG_END" -> { }
            else -> if (line.contains(";")) _logLines.value = _logLines.value + line
        }
    }

    fun send(cmd: String) {
        scope.launch {
            try {
                writer?.write(cmd)
                writer?.flush()
            } catch (_: Exception) {}
        }
    }

    fun disconnect() {
        scope.launch {
            try { socket?.close() } catch (_: Exception) {}
            _connected.value = false
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/data/Params.kt
package com.example.boiler.data

data class ParamDef(
    val id: Int,
    val title: String,
    val unit: String,
    val min: Float,
    val max: Float,
    val step: Float,
    val group: String,
    val hint: String,
    val readOnly: Boolean = false
)

data class GroupDef(val key: String, val title: String)

object Params {
    val groups = listOf(
        GroupDef("pid_air", "ПИД ВОЗДУХА"),
        GroupDef("pid_adr", "ПИД ДЫМОСОСА"),
        GroupDef("gas", "ГАЗ, ПАР, ЛИМИТЫ"),
        GroupDef("ign", "РОЗЖИГ"),
        GroupDef("warm", "ПРОГРЕВ"),
        GroupDef("water", "ВОДА"),
        GroupDef("meo", "МЭО И AS5600"),
        GroupDef("cal", "КАЛИБРОВКИ"),
        GroupDef("serv", "СЕРВИС И ЛОГИ"),
        GroupDef("svc", "РЕМОНТНЫЕ РАБОТЫ"),
        GroupDef("misc", "СЛУЖЕБНЫЕ")
    )

    val all: List<ParamDef> = listOf(
        ParamDef(1, "Kp (Воздух)", "", 0f, 200f, 1f, "pid_air", "Пропорциональный коэффициент воздуха."),
        ParamDef(2, "Ki (Воздух)", "", 0f, 10f, 0.1f, "pid_air", "Интегральный коэффициент воздуха."),
        ParamDef(3, "Kd (Воздух)", "", 0f, 20f, 0.5f, "pid_air", "Дифференциальный коэффициент воздуха."),
        ParamDef(4, "AIR_RAMP", "", 0.0005f, 0.01f, 0.0005f, "pid_air", "Скорость нарастания уставки воздуха."),
        ParamDef(5, "AIR_MAX", "кПа", 0.10f, 0.35f, 0.01f, "pid_air", "Жёсткий максимум воздуха."),
        ParamDef(6, "Kp (Дым)", "", 0f, 20f, 0.1f, "pid_adr", "Пропорциональный коэффициент дымососа."),
        ParamDef(7, "Ki (Дым)", "", 0f, 5f, 0.05f, "pid_adr", "Интегральный коэффициент дымососа."),
        ParamDef(8, "Kd (Дым)", "", 0f, 5f, 0.05f, "pid_adr", "Дифференциальный коэффициент дымососа."),
        ParamDef(9, "Уст. разр.", "Па", -250f, 250f, 1f, "pid_adr", "Целевое разряжение."),
        ParamDef(10, "Допуск разр.", "Па", 5f, 100f, 1f, "pid_adr", "Отклонение для «АВАРИЯ РАЗРЯЖЕНИЯ»."),
        ParamDef(11, "Лимит газа", "кПа", 0.20f, 0.80f, 0.01f, "gas", "Жёсткий максимум газа."),
        ParamDef(12, "Порог газа", "кПа", 0.30f, 1.00f, 0.01f, "gas", "Порог предупреждения «ПРЕВЫШЕНО ДАВЛЕНИЕ ГАЗА»."),
        ParamDef(13, "Уставка пара", "МПа", 0.20f, 1.50f, 0.01f, "gas", "Рабочая уставка пара."),
        ParamDef(14, "Порог пара", "МПа", 0.40f, 1.50f, 0.01f, "gas", "Предупреждение «БОЛЬШОЕ ДАВЛЕНИЕ ПАРА»."),
        ParamDef(15, "Крит. пар", "МПа", 0.60f, 2.50f, 0.01f, "gas", "≥1.00 — снижение газа; ≥2.00 — закрыть газ."),
        ParamDef(16, "Kp газа (пар)", "", 0f, 100f, 0.1f, "gas", "Пропорциональный коэффициент газового ПИД."),
        ParamDef(17, "Ki газа (пар)", "", 0f, 10f, 0.05f, "gas", "Интегральный коэффициент газового ПИД."),
        ParamDef(18, "Газ мин.", "кПа", 0f, 0.10f, 0.005f, "gas", "Минимальное давление газа."),
        ParamDef(19, "T_PREP_IGN", "с", 3f, 30f, 1f, "ign", "Обратный отсчёт до розжига."),
        ParamDef(20, "T_PILOT_OPEN", "с", 10f, 60f, 1f, "ign", "Время открытия запального КЭГ-15."),
        ParamDef(21, "T_SPARK_ON", "с", 2f, 20f, 1f, "ign", "Время включения искры."),
        ParamDef(22, "T_SPARK_OFF", "с", 5f, 40f, 1f, "ign", "Пауза искры."),
        ParamDef(23, "T_IGN_ATTEMPT", "с", 10f, 60f, 1f, "ign", "Окно ожидания факела по АДП."),
        ParamDef(24, "T_MCONF", "с", 1f, 10f, 1f, "ign", "Пауза после закрытия запальника."),
        ParamDef(25, "T_RETRY_DELAY", "с", 10f, 300f, 1f, "ign", "Пауза между попытками."),
        ParamDef(26, "N_IGN_ATTEMPTS", "", 1f, 5f, 1f, "ign", "Число попыток на горелку."),
        ParamDef(27, "T_AFTER_SUCCESS", "с", 5f, 120f, 1f, "ign", "Стабилизация после розжига 2-й."),
        ParamDef(28, "T_PAUSE_IGN_2", "с", 10f, 300f, 1f, "ign", "Пауза до 2-й горелки."),
        ParamDef(29, "GAS_IGN_PRESSURE", "кПа", 0.05f, 0.30f, 0.01f, "ign", "Газ на розжиге."),
        ParamDef(30, "AIR_IGN_BASE", "кПа", 0.02f, 0.10f, 0.005f, "ign", "Воздух на розжиге."),
        ParamDef(31, "T_WARMUP", "мин", 5f, 120f, 1f, "warm", "Длительность прогрева (минуты)."),
        ParamDef(32, "GAS_WARMUP", "кПа", 0.10f, 0.40f, 0.01f, "warm", "Стартовая уставка газа на прогреве."),
        ParamDef(33, "GAS_WARMUP_FB", "кПа", 0.20f, 0.55f, 0.01f, "warm", "Подъём газа, если пар не достиг 0.6."),
        ParamDef(34, "Цель воды", "%", 20f, 90f, 1f, "water", "Уровень, до которого доливается вода."),
        ParamDef(35, "Нижн. порог", "%", 10f, 50f, 1f, "water", "Ниже — открытие клапана."),
        ParamDef(36, "Верхн. порог", "%", 50f, 90f, 1f, "water", "Выше — закрытие клапана."),
        ParamDef(37, "Время шага", "мс", 500f, 5000f, 100f, "water", "Длительность шага привода."),
        ParamDef(38, "Защита мотора", "мс", 1000f, 10000f, 100f, "water", "Максимальное время работы привода."),
        ParamDef(39, "Пауза активная", "мс", 1000f, 10000f, 100f, "water", "Пауза между активными шагами."),
        ParamDef(40, "Пауза коррекции", "мс", 5000f, 60000f, 500f, "water", "Пауза между корректирующими шагами."),
        ParamDef(41, "W_CORR_LO", "%", 20f, 50f, 1f, "water", "Верхняя граница зоны коррекции снизу."),
        ParamDef(42, "Кран вода 0", "°", 0f, 360f, 0.1f, "meo", "Угол AS5600 при закрытом кране воды."),
        ParamDef(43, "Кран вода 100", "°", 0f, 360f, 0.1f, "meo", "Угол AS5600 при открытом кране воды."),
        ParamDef(44, "Кран газ 0", "°", 0f, 360f, 0.1f, "meo", "Угол AS5600 при закрытом кране газа."),
        ParamDef(45, "Кран газ 100", "°", 0f, 360f, 0.1f, "meo", "Угол AS5600 при открытом кране газа."),
        ParamDef(46, "Угол розжига газа", "°", 0f, 100f, 1f, "meo", "Положение МЭО газа на розжиге. Подбирается при ПНР."),
        ParamDef(47, "Пауза реверса", "мс", 50f, 500f, 10f, "meo", "Пауза при реверсе МЭО."),
        ParamDef(48, "Допуск положения", "°", 0.5f, 10f, 0.5f, "meo", "Допуск «закрыт / открыт»."),
        ParamDef(49, "Калибровка газа", "кПа", -0.05f, 0.05f, 0.001f, "cal", "Смещение нуля датчика газа."),
        ParamDef(50, "Калибровка воздуха", "кПа", -0.05f, 0.05f, 0.001f, "cal", "Смещение нуля датчика воздуха."),
        ParamDef(51, "Калибровка разр.", "Па", -50f, 50f, 1f, "cal", "Смещение нуля датчика разряжения."),
        ParamDef(52, "Калибровка пара", "МПа", -0.05f, 0.05f, 0.001f, "cal", "Смещение нуля датчика пара."),
        ParamDef(53, "Калибровка T воды", "°C", -20f, 20f, 0.5f, "cal", "Смещение температуры воды."),
        ParamDef(54, "Калибровка T дыма", "°C", -20f, 20f, 0.5f, "cal", "Смещение температуры дыма."),
        ParamDef(55, "Интервал логов", "мин", 1f, 1440f, 1f, "serv", "Частота записи в LOG_*.CSV (минуты)."),
        ParamDef(56, "Звук", "", 0f, 1f, 1f, "serv", "Разрешение звуковой сигнализации."),
        ParamDef(57, "Резерв 57", "", 0f, 1f, 1f, "serv", "Резерв."),
        ParamDef(58, "Макс. ход МЭО", "с", 10f, 120f, 1f, "serv", "Максимальное время полного хода МЭО."),
        ParamDef(59, "Порог STOP", "кПа", 0.005f, 0.05f, 0.005f, "serv", "Порог газа для продувки."),
        ParamDef(60, "Скорость снижения", "кПа/с", 0.002f, 0.05f, 0.002f, "serv", "Скорость снижения газа."),
        ParamDef(61, "Время снижения", "с", 10f, 300f, 1f, "serv", "Максимальное время снижения."),
        ParamDef(62, "Длит. продувки", "с", 10f, 300f, 1f, "serv", "Длительность продувки при остановке."),
        ParamDef(63, "Версия ПО", "", 0f, 100f, 0f, "misc", "Версия прошивки.", true),
        ParamDef(64, "Версия прил.", "", 0f, 100f, 0f, "misc", "Версия приложения.", true),
        ParamDef(65, "Серийный №", "", 0f, 999999f, 0f, "misc", "Серийный номер котла.", true),
        ParamDef(66, "Наработка, ч", "ч", 0f, 999999f, 0f, "misc", "Наработка в часах.", true),
        ParamDef(67, "Наработка, д", "д", 0f, 99999f, 0f, "misc", "Наработка в днях.", true),
        ParamDef(68, "Запусков", "", 0f, 999999f, 0f, "misc", "Счётчик запусков.", true),
        ParamDef(69, "Аварий", "", 0f, 999999f, 0f, "misc", "Счётчик аварий.", true),
        ParamDef(70, "Неудач розжига", "", 0f, 999999f, 0f, "misc", "Счётчик неудачных розжигов.", true),
        ParamDef(71, "Код посл. аварии", "", 0f, 999f, 0f, "misc", "Код последней аварии.", true),
        ParamDef(72, "Время посл. аварии", "", 0f, 2e9f, 0f, "misc", "Время последней аварии (unix).", true),
        ParamDef(73, "Дата калибровки", "", 0f, 2e9f, 0f, "misc", "Дата последней калибровки.", true),
        ParamDef(74, "Дата ТО", "", 0f, 2e9f, 0f, "misc", "Дата последнего ТО.", true),
        ParamDef(75, "Резерв", "", 0f, 100f, 0f, "misc", "Резерв.", true)
    )

    fun byGroup(g: String) = all.filter { it.group == g }
    fun byId(id: Int) = all.firstOrNull { it.id == id }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/vm/BoilerViewModel.kt
package com.example.boiler.vm

import androidx.lifecycle.ViewModel
import com.example.boiler.bt.BtService
import com.example.boiler.bt.Protocol
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

class BoilerViewModel : ViewModel() {
    val bt = BtService()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val _polling = MutableStateFlow(false)
    val polling: StateFlow<Boolean> = _polling

    fun connect(address: String) {
        bt.connect(address)
        startPolling()
    }

    private fun startPolling() {
        if (_polling.value) return
        _polling.value = true
        scope.launch {
            while (_polling.value) {
                bt.send(Protocol.getStatus())
                delay(2000)
            }
        }
    }

    fun stopPolling() { _polling.value = false }
    fun requestParam(id: Int) = bt.send(Protocol.getParam(id))
    fun setParam(id: Int, v: Float) = bt.send(Protocol.setParam(id, v))
    fun requestLog(date: String) = bt.send(Protocol.getLog(date))
    fun stop() = bt.send(Protocol.stop())
    fun reset() = bt.send(Protocol.reset())

    override fun onCleared() {
        super.onCleared()
        stopPolling()
        bt.disconnect()
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/theme/Theme.kt
package com.example.boiler.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

val Bg = Color(0xFF15181C)
val Panel = Color(0xFF111821)
val Border = Color(0xFF1C2531)
val TextCol = Color(0xFFE3EBF4)
val Muted = Color(0xFF8FA2B6)
val Dim = Color(0xFF5F7183)
val Cyan = Color(0xFF00D4FF)
val Green = Color(0xFF2ECC71)
val Yellow = Color(0xFFF1C40F)
val Red = Color(0xFFE74C3C)
val Blue = Color(0xFF0D6EFD)

private val Scheme = darkColorScheme(
    background = Bg, surface = Panel, onBackground = TextCol,
    onSurface = TextCol, primary = Blue, secondary = Cyan, error = Red
)

@Composable
fun BoilerTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = Scheme, content = content)
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/components/Common.kt
package com.example.boiler.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.boiler.ui.theme.*

@Composable
fun TopBar(title: String, online: Boolean) {
    Row(
        Modifier.fillMaxWidth().height(44.dp).background(Panel)
            .border(1.dp, Border).padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Text(title, color = TextCol, fontWeight = FontWeight.Bold, fontSize = 13.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(7.dp).background(if (online) Green else Red, RoundedCornerShape(50)))
            Spacer(Modifier.width(4.dp))
            Text(if (online) "ONLINE" else "OFFLINE",
                color = if (online) Green else Red, fontSize = 9.sp)
        }
    }
}

@Composable
fun RowKV(k: String, v: String, color: Color = TextCol) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(k, color = Muted, fontSize = 10.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(0.5f))
        Text(v, color = color, fontWeight = FontWeight.SemiBold, fontSize = 10.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(0.5f), textAlign = TextAlign.End)
    }
}

@Composable
fun BigButton(label: String, onClick: () -> Unit, primary: Boolean = false) {
    Box(
        Modifier.fillMaxWidth().height(40.dp)
            .background(if (primary) Blue else Panel, RoundedCornerShape(9.dp))
            .border(1.dp, if (primary) Blue else Border, RoundedCornerShape(9.dp))
            .clickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Text(label, color = if (primary) Color.White else TextCol,
            fontWeight = FontWeight.SemiBold, fontSize = 11.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun MenuItem(icon: String, label: String, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 3.dp)
            .background(Panel, RoundedCornerShape(9.dp))
            .border(1.dp, Border, RoundedCornerShape(9.dp))
            .clickable { onClick() }
            .padding(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.size(24.dp).background(Color(0xFF16222F), RoundedCornerShape(6.dp)),
            contentAlignment = Alignment.Center) {
            Text(icon, color = Cyan, fontSize = 11.sp)
        }
        Spacer(Modifier.width(6.dp))
        Text(label, color = TextCol, fontSize = 11.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text("›", color = Dim, fontSize = 14.sp)
    }
}

@Composable
fun WarningDialog(title: String, text: String, onOk: () -> Unit) {
    Box(Modifier.fillMaxSize().background(Color(0xB3000000)),
        contentAlignment = Alignment.Center) {
        Column(
            Modifier.padding(14.dp).background(Panel, RoundedCornerShape(12.dp))
                .border(1.dp, Color(0xFF243447), RoundedCornerShape(12.dp))
                .padding(12.dp)
        ) {
            Text(title, color = Yellow, fontWeight = FontWeight.Bold, fontSize = 11.sp)
            Spacer(Modifier.height(4.dp))
            Text(text, color = Muted, fontSize = 9.sp, lineHeight = 12.sp)
            Spacer(Modifier.height(8.dp))
            BigButton("ОК", onOk, primary = true)
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/HomeScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun HomeScreen(nav: NavController, vm: BoilerViewModel) {
    val status by vm.bt.status.collectAsState()
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar("Котёл · Инженер", online)
        Column(Modifier.padding(10.dp)) {
            RowKV("Режим", status["MODE"] ?: "—", Green)
            RowKV("Газ", (status["GAS"] ?: "—") + " кПа")
            RowKV("Пар", (status["STM"] ?: "—") + " МПа")
            RowKV("Вода", (status["WATER"] ?: "—") + "%", Green)
            RowKV("Дата", "23-12-2026")
            Spacer(Modifier.height(6.dp))
            MenuItem("◉", "Монитор") { nav.navigate("monitor") }
            MenuItem("⚙", "Настройка") { nav.navigate("settings") }
            MenuItem("▤", "Журнал") { nav.navigate("journal") }
            MenuItem("?", "Инструкция") { nav.navigate("help") }
            MenuItem("☰", "Настройка приложения") { nav.navigate("appsettings") }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/MonitorScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun MonitorScreen(nav: NavController, vm: BoilerViewModel) {
    val s by vm.bt.status.collectAsState()
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar("Монитор", online)
        Column(Modifier.padding(10.dp).weight(1f)) {
            RowKV("Режим", s["MODE"] ?: "—", Green)
            RowKV("Газ", (s["GAS"] ?: "—") + " кПа")
            RowKV("Воздух", (s["AIR"] ?: "—") + " кПа", Cyan)
            RowKV("Разряжение", (s["ADR"] ?: "—") + " Па")
            RowKV("Пар", (s["STM"] ?: "—") + " МПа", Yellow)
            RowKV("Т. воды", (s["WT"] ?: "—") + " °C")
            RowKV("Т. дыма", (s["FT"] ?: "—") + " °C")
            RowKV("Уровень", (s["WATER"] ?: "—") + "%", Green)
            RowKV("Кран вода", "10% · 6.0°", Cyan)
            RowKV("Кран газ", "0% · 0.0°", Green)
            RowKV("Аварий", "0", Green)
        }
        Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
            Box(Modifier.weight(1f)) { BigButton("Настройка", { nav.navigate("settings") }, primary = true) }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/SettingsScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.data.Params
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun SettingsScreen(nav: NavController, vm: BoilerViewModel) {
    var warned by remember { mutableStateOf(false) }
    val online by vm.bt.connected.collectAsState()
    Box(Modifier.fillMaxSize().background(Bg)) {
        Column(Modifier.fillMaxSize()) {
            TopBar("Настройка", online)
            Column(Modifier.padding(10.dp).weight(1f)) {
                val icons = mapOf(
                    "pid_air" to "↗", "pid_adr" to "↗", "gas" to "Δ",
                    "ign" to "✦", "warm" to "◷", "water" to "💧",
                    "meo" to "⤢", "cal" to "◎", "serv" to "▤",
                    "svc" to "⚙", "misc" to "≡"
                )
                Params.groups.forEach { g ->
                    MenuItem(icons[g.key] ?: "•", g.title) { nav.navigate("group/" + g.key) }
                }
            }
            Row(Modifier.padding(8.dp)) {
                BigButton("Назад") { nav.popBackStack() }
            }
        }
        if (!warned) {
            WarningDialog(
                "Внимание!",
                "Вы открываете настройки. Изменение параметров влияет на безопасность котла. Убедитесь, что котёл в безопасном режиме."
            ) { warned = true }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/GroupScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.data.Params
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun GroupScreen(nav: NavController, vm: BoilerViewModel, group: String) {
    val list = Params.byGroup(group)
    val title = Params.groups.firstOrNull { it.key == group }?.title ?: group
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar(title, online)
        Column(Modifier.padding(10.dp).weight(1f)) {
            list.forEach { p ->
                MenuItem("•", p.title) { nav.navigate("param/" + p.id) }
            }
        }
        Row(Modifier.padding(8.dp)) {
            BigButton("Назад") { nav.popBackStack() }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/ParamScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavController
import com.example.boiler.data.Params
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun ParamScreen(nav: NavController, vm: BoilerViewModel, id: Int) {
    val def = Params.byId(id) ?: return
    var value by remember { mutableStateOf((def.min + def.max) / 2f) }
    var confirm by remember { mutableStateOf(false) }
    val online by vm.bt.connected.collectAsState()
    Box(Modifier.fillMaxSize().background(Bg)) {
        Column(Modifier.fillMaxSize()) {
            TopBar(def.title, online)
            Column(Modifier.padding(10.dp).weight(1f)) {
                RowKV("Текущее", "%.2f %s".format(value, def.unit), Yellow)
                RowKV("Диапазон", def.min.toString() + " … " + def.max.toString())
                RowKV("Статус", "НОРМА", Green)
                Spacer(Modifier.height(8.dp))
                if (!def.readOnly) {
                    Slider(
                        value = value,
                        onValueChange = { value = it },
                        valueRange = def.min..def.max,
                        steps = ((def.max - def.min) / def.step).toInt().coerceIn(0, 100)
                    )
                    Spacer(Modifier.height(6.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.weight(1f)) { BigButton("−") { value = (value - def.step).coerceAtLeast(def.min) } }
                        Box(Modifier.weight(1f).background(Panel).padding(6.dp),
                            contentAlignment = Alignment.Center) {
                            Text("%.2f".format(value), color = TextCol,
                                fontWeight = FontWeight.Bold, fontSize = 18.sp,
                                maxLines = 1, textAlign = TextAlign.Center)
                        }
                        Box(Modifier.weight(1f)) { BigButton("+") { value = (value + def.step).coerceAtMost(def.max) } }
                    }
                } else {
                    RowKV("Значение", "%.2f %s".format(value, def.unit), Cyan)
                }
                Spacer(Modifier.height(6.dp))
                Text(def.hint, color = Muted, fontSize = 9.sp, lineHeight = 12.sp)
            }
            Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
                if (!def.readOnly) {
                    Box(Modifier.weight(1f)) { BigButton("Далее") {
                        val next = if (id < 75) id + 1 else 1
                        nav.navigate("param/" + next)
                    } }
                    Box(Modifier.weight(1f)) { BigButton("Сохранить", { confirm = true }, primary = true) }
                }
            }
        }
        if (confirm) {
            WarningDialog(
                "Предупреждение",
                "Вы изменяете критический параметр: " + value + " " + def.unit + ". Это влияет на безопасность и расход газа."
            ) {
                confirm = false
                vm.setParam(id, value)
                nav.popBackStack()
            }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/JournalScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun JournalScreen(nav: NavController, vm: BoilerViewModel) {
    val days = (1..31).toList()
    val recorded = (7..23).toSet()
    val today = 23
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar("Журнал", online)
        Column(Modifier.padding(10.dp).weight(1f)) {
            RowKV("Месяц", "Декабрь 2026")
            RowKV("Сегодня", "23-12-2026")
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                listOf("Пн","Вт","Ср","Чт","Пт","Сб","Вс").forEach {
                    Text(it, color = Dim, fontSize = 8.sp, modifier = Modifier.weight(1f))
                }
            }
            LazyVerticalGrid(columns = GridCells.Fixed(7), modifier = Modifier.weight(1f)) {
                items(days) { d ->
                    Box(
                        Modifier.aspectRatio(1f).padding(2.dp)
                            .background(
                                when { d == today -> Blue; d in recorded -> Color(0xFF0F1620); else -> Color(0xFF0B1219) },
                                RoundedCornerShape(7.dp)
                            )
                            .clickable { nav.navigate("charts/23-12-2026") },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(d.toString(), color = Color(0xFFC9D6E4), fontSize = 9.sp)
                    }
                }
            }
            Text("Точка под датой — есть записи.", color = Muted, fontSize = 9.sp)
        }
        Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
            Box(Modifier.weight(1f)) { BigButton("Дата", { nav.navigate("charts/23-12-2026") }, primary = true) }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/ChartsScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun ChartsScreen(nav: NavController, vm: BoilerViewModel, date: String) {
    var tab by remember { mutableStateOf(0) }
    val tabs = listOf("Сводка","Газ","Пар","Вода")
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar(date, online)
        Column(Modifier.padding(10.dp).weight(1f)) {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                tabs.forEachIndexed { i, t ->
                    Box(Modifier.background(
                        if (i == tab) Color(0xFF12351F) else Color(0xFF0F1620),
                        RoundedCornerShape(50)
                    ).clickable { tab = i }.padding(horizontal = 8.dp, vertical = 4.dp)) {
                        Text(t, color = if (i == tab) Green else Muted, fontSize = 9.sp)
                    }
                }
            }
            Spacer(Modifier.height(6.dp))
            when (tab) {
                0 -> SummaryCharts()
                1 -> LineChart("Газ, кПа", listOf(0.44f,0.45f,0.46f,0.47f,0.45f,0.46f,0.48f,0.46f,0.45f,0.46f,0.45f,0.46f), Cyan, 0.42f, 0.49f)
                2 -> LineChart("Пар, МПа", listOf(0.55f,0.56f,0.58f,0.59f,0.58f,0.60f,0.58f,0.59f,0.58f,0.57f,0.58f,0.59f), Yellow, 0.54f, 0.61f)
                3 -> Column {
                    LineChart("Вода, %", listOf(45f,48f,50f,52f,50f,49f,51f,50f,50f,49f,50f,52f), Green, 40f, 60f, 90.dp)
                    Spacer(Modifier.height(6.dp))
                    LineChart("Разряжение, Па", listOf(-25f,-26f,-25f,-24f,-25f,-26f,-27f,-25f,-24f,-25f,-25f,-26f), Cyan, -30f, -20f, 90.dp)
                }
            }
        }
        Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
            Box(Modifier.weight(1f)) { BigButton("Дата", { nav.navigate("journal") }, primary = true) }
        }
    }
}

@Composable
fun SummaryCharts() {
    Column {
        MiniChart("Газ", listOf(0.44f,0.45f,0.46f,0.47f,0.45f,0.46f,0.48f,0.46f), Cyan, 0.42f, 0.49f)
        Spacer(Modifier.height(4.dp))
        MiniChart("Пар", listOf(0.55f,0.57f,0.58f,0.59f,0.58f,0.60f,0.58f,0.59f), Yellow, 0.54f, 0.61f)
        Spacer(Modifier.height(4.dp))
        MiniChart("Вода", listOf(45f,48f,50f,52f,50f,49f,51f,50f), Green, 40f, 60f)
    }
}

@Composable
fun MiniChart(title: String, data: List<Float>, color: Color, min: Float, max: Float) {
    Column(Modifier.background(Panel).padding(6.dp)) {
        Text(title, color = Muted, fontSize = 9.sp)
        Spacer(Modifier.height(2.dp))
        Canvas(Modifier.fillMaxWidth().height(50.dp)) {
            val w = size.width; val h = size.height
            val path = Path()
            data.forEachIndexed { i, v ->
                val x = w / (data.size - 1) * i
                val y = h - ((v - min) / (max - min)) * h
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            drawPath(path, color, style = Stroke(2f))
        }
    }
}

@Composable
fun LineChart(title: String, data: List<Float>, color: Color, min: Float, max: Float, height: androidx.compose.ui.unit.Dp = 160.dp) {
    Column(Modifier.background(Panel).padding(6.dp)) {
        Text(title, color = Muted, fontSize = 9.sp)
        Spacer(Modifier.height(2.dp))
        Canvas(Modifier.fillMaxWidth().height(height)) {
            val w = size.width; val h = size.height
            for (i in 0..4) {
                val y = h / 4 * i
                drawLine(Color(0xFF1A2431), Offset(0f, y), Offset(w, y), 1f)
            }
            val path = Path()
            data.forEachIndexed { i, v ->
                val x = w / (data.size - 1) * i
                val y = h - ((v - min) / (max - min)) * h
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            drawPath(path, color, style = Stroke(2f))
        }
        Spacer(Modifier.height(4.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            StatBox("сред", "%.2f".format(data.average()), color)
            StatBox("мин", "%.2f".format(data.minOrNull() ?: 0f), TextCol)
            StatBox("макс", "%.2f".format(data.maxOrNull() ?: 0f), TextCol)
        }
    }
}

@Composable
fun StatBox(label: String, value: String, color: Color) {
    Column(Modifier.background(Color(0xFF0B1219)).padding(4.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Text(label.uppercase(), color = Dim, fontSize = 8.sp)
        Text(value, color = color, fontSize = 11.sp)
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/HelpScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*

@Composable
fun HelpScreen(nav: NavController) {
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar("Инструкция", true)
        Column(Modifier.padding(10.dp).weight(1f)) {
            listOf(
                "1. Назначение", "2. Принцип работы", "3. Розжиг", "4. Прогрев",
                "5. Пар и лимит газа", "6. Вода", "7. МЭО и AS5600",
                "8. Аварии", "9. Калибровки", "10. Логирование"
            ).forEach { t -> RowKV(t, "›", Dim) }
            Spacer(Modifier.height(6.dp))
            RowKV("Лимит газа", "0.55 кПа ›", Yellow)
            RowKV("Уставка пара", "0.60 МПа ›")
            RowKV("Разряжение", "−25 Па ›")
        }
        Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
            Box(Modifier.weight(1f)) { BigButton("Настройка", { nav.navigate("settings") }, primary = true) }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/ui/screens/AppSettingsScreen.kt
package com.example.boiler.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.example.boiler.ui.components.*
import com.example.boiler.ui.theme.*
import com.example.boiler.vm.BoilerViewModel

@Composable
fun AppSettingsScreen(nav: NavController, vm: BoilerViewModel) {
    val online by vm.bt.connected.collectAsState()
    Column(Modifier.fillMaxSize().background(Bg)) {
        TopBar("Настройка приложения", online)
        Column(Modifier.padding(10.dp).weight(1f)) {
            RowKV("Устройство", "HC-05", Cyan)
            RowKV("Скорость", "115200")
            RowKV("Статус", if (online) "ОНЛАЙН" else "ОФФЛАЙН", if (online) Green else Red)
            RowKV("Единицы", "кПа / МПа / Па / °C")
            RowKV("Формат даты", "ДД-ММ-ГГГГ")
            RowKV("Язык", "Русский")
            RowKV("Интервал опроса", "2 с")
            RowKV("Лог интервал", "60 мин")
            RowKV("Версия ПО", "1.0.2")
            RowKV("Прошивка", "3.1")
        }
        Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) { BigButton("Назад") { nav.popBackStack() } }
            Box(Modifier.weight(1f)) { BigButton("Сохранить", primary = true) {} }
        }
    }
}
EOF

cat <<'EOF' > app/src/main/java/com/example/boiler/MainActivity.kt
package com.example.boiler

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.example.boiler.ui.screens.*
import com.example.boiler.ui.theme.BoilerTheme
import com.example.boiler.vm.BoilerViewModel

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            BoilerTheme { AppNav() }
        }
    }
}

@Composable
fun AppNav() {
    val nav = rememberNavController()
    val vm: BoilerViewModel = viewModel()
    NavHost(nav, startDestination = "home") {
        composable("home") { HomeScreen(nav, vm) }
        composable("monitor") { MonitorScreen(nav, vm) }
        composable("settings") { SettingsScreen(nav, vm) }
        composable("group/{g}") { back ->
            val g = back.arguments?.getString("g") ?: "pid_air"
            GroupScreen(nav, vm, g)
        }
        composable("param/{id}") { back ->
            val id = back.arguments?.getString("id")?.toIntOrNull() ?: 1
            ParamScreen(nav, vm, id)
        }
        composable("journal") { JournalScreen(nav, vm) }
        composable("charts/{date}") { back ->
            val date = back.arguments?.getString("date") ?: ""
            ChartsScreen(nav, vm, date)
        }
        composable("help") { HelpScreen(nav) }
        composable("appsettings") { AppSettingsScreen(nav, vm) }
    }
}
EOF

echo "Project files generated successfully."
