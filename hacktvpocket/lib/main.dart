import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:hackrf_flutter/hackrf_flutter.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _hackrfFlutterPlugin = HackrfFlutter();
  String _status = 'Initializing...';
  bool _isTransmitting = false;
  bool _isInitialized = false;
  int _packetsSent = 0;
  double _txVgaGain = 30.0;

  final List<String> _logMessages = [];
  final ScrollController _logScrollController = ScrollController();
  Uint8List? _iqData;

  @override
  void initState() {
    super.initState();
    _initHackrfDevice();
  }

  @override
  void dispose() {
    if (_isTransmitting) {
      _stopTransmission();
    }
    super.dispose();
  }

  void _log(String message) {
    if (!mounted) return;
    final timestamp =
        DateTime.now().toIso8601String().split('T').last.substring(0, 12);
    setState(() {
      _logMessages.add('$timestamp: $message');
      if (_logMessages.length > 100) {
        _logMessages.removeAt(0);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScrollController.hasClients) {
        _logScrollController.animateTo(
          _logScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _initHackrfDevice() async {
    _log('Initializing HackRF...');
    setState(() => _status = 'Searching for HackRF...');
    try {
      bool? initialized = await _hackrfFlutterPlugin.init();
      if (mounted) {
        if (initialized ?? false) {
          _isInitialized = true;
          int? boardId = await _hackrfFlutterPlugin.getBoardId();
          _log('HackRF Initialized! Board ID: $boardId');
          setState(() =>
              _status = 'HackRF Ready! Board ID: $boardId. Generating signal...');
          _log('Generating NTSC IQ data...');
          _generateNtscPacket();
          _log('IQ packet generated (${_iqData?.lengthInBytes} bytes).');
          setState(() =>
              _status = 'Ready to Transmit NTSC Color Bars on 427.25 MHz');
        } else {
          _isInitialized = false;
          _log('Failed to initialize HackRF.');
          setState(
              () => _status = 'Failed to initialize HackRF. Is it connected?');
        }
      }
    } catch (e) {
      _log('ERROR: ${e.toString()}');
      if (mounted) {
        setState(() => _status = 'Error: ${e.toString()}');
      }
    }
  }

  Future<void> _startTransmission() async {
    if (!_isInitialized || _iqData == null) {
      final msg = 'Error: HackRF not ready or signal not generated.';
      _log(msg);
      setState(() => _status = msg);
      return;
    }
    _packetsSent = 0;
    _log('Starting transmission...');
    setState(() {
      _isTransmitting = true;
      _status = 'Configuring transmitter...';
    });
    try {
      _log('Setting frequency to 427.25 MHz...');
      await _hackrfFlutterPlugin.setFrequency(427250000);
      _log('Setting sample rate to 8 MSPS...');
      await _hackrfFlutterPlugin.setSampleRate(8000000); // Using 8MHz as per common practice
      _log('Setting initial TX VGA gain to ${_txVgaGain.round()}...');
      await _hackrfFlutterPlugin.setTxVgaGain(_txVgaGain.round());
      _log('Starting TX mode...');
      await _hackrfFlutterPlugin.startTx();
      _log('Transmission loop started.');
      setState(() => _status = 'TRANSMITTING... (Packets: $_packetsSent)');

      while (_isTransmitting) {
        await _hackrfFlutterPlugin.sendData(_iqData!);
        _packetsSent++;
        if (mounted) {
          setState(() {
            _status = 'TRANSMITTING... (Packets: $_packetsSent)';
          });
        }
      }
    } catch (e) {
      _log('TRANSMISSION ERROR: ${e.toString()}');
      _log('Transmission stopped after $_packetsSent packets.');
      if (mounted) {
        setState(() => _status = 'Error during transmission: ${e.toString()}');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isTransmitting = false;
        });
      }
    }
  }

  Future<void> _stopTransmission() async {
    if (!_isTransmitting) return;
    _log('Stopping transmission...');
    _isTransmitting = false;
    try {
      await _hackrfFlutterPlugin.stopTx();
      _log('TX stopped successfully.');
      if (mounted) {
        setState(() => _status = 'Transmission stopped.');
      }
    } catch (e) {
      _log('ERROR stopping TX: ${e.toString()}');
      if (mounted) {
        setState(() => _status = 'Error stopping TX: ${e.toString()}');
      }
    }
  }

  Future<void> _updateGain(double newGain) async {
    setState(() {
      _txVgaGain = newGain;
    });
    if (_isTransmitting) {
      _log('Updating TX gain to ${_txVgaGain.round()}...');
      try {
        await _hackrfFlutterPlugin.setTxVgaGain(_txVgaGain.round());
      } catch (e) {
        _log('Error updating gain: ${e.toString()}');
      }
    }
  }

  void _generateNtscPacket() {
    final NtscSignalGenerator generator = NtscSignalGenerator();
    final Float32List fullFrameIq = generator.generateFullFrame();

    const int hackrfPacketSize = 262144;
    final iqPacket = Int8List(hackrfPacketSize);

    int bytesWritten = 0;
    int frameOffset = 0;
    while(bytesWritten < hackrfPacketSize) {
      final remainingInPacket = hackrfPacketSize - bytesWritten;
      final remainingInFrame = fullFrameIq.lengthInBytes - frameOffset;
      final toWrite = min(remainingInPacket, remainingInFrame);

      for (int i = 0; i < toWrite; i+=2) {
          // Scale I and Q samples to signed 8-bit
          iqPacket[bytesWritten + i] = (fullFrameIq[frameOffset + i] * 127.0).round().clamp(-128, 127);
          iqPacket[bytesWritten + i + 1] = (fullFrameIq[frameOffset + i + 1] * 127.0).round().clamp(-128, 127);
      }

      bytesWritten += toWrite;
      frameOffset += toWrite;
      if (frameOffset >= fullFrameIq.lengthInBytes) {
          frameOffset = 0; // Loop the frame data if packet isn't full
      }
    }

    _iqData = iqPacket.buffer.asUint8List();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('HackRF NTSC Transmitter')),
        body: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            children: <Widget>[
              const Text('Status:', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(_status, style: const TextStyle(fontSize: 16), textAlign: TextAlign.center),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton.icon(
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Start TX'),
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                    onPressed: (_isInitialized && !_isTransmitting) ? _startTransmission : null,
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop TX'),
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                    onPressed: _isTransmitting ? _stopTransmission : null,
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Text('Transmit Gain (0-47): ${_txVgaGain.round()}'),
              Slider(
                value: _txVgaGain,
                min: 0,
                max: 47,
                divisions: 47,
                label: _txVgaGain.round().toString(),
                onChanged: _isInitialized ? (value) => _updateGain(value) : null,
              ),
              const Divider(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Logs', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  TextButton(onPressed: () => setState(() => _logMessages.clear()), child: const Text('Clear Logs'))
                ],
              ),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(8.0),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey),
                    borderRadius: BorderRadius.circular(5.0),
                  ),
                  child: ListView.builder(
                    controller: _logScrollController,
                    itemCount: _logMessages.length,
                    itemBuilder: (context, index) {
                      return Text(
                        _logMessages[index],
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A dedicated class to generate an NTSC signal, modeled after the working Go reference.
class NtscSignalGenerator {
  final double sampleRate = 8e6; // Using 8MHz sample rate
  final double frameRate = 30000.0 / 1001.0;
  final int linesPerFrame = 525;
  final double fsc = 3579545.0;

  final double levelSync = -40.0;
  final double levelBlank = 0.0;
  final double levelBlack = 7.5;
  final double levelWhite = 100.0;
  final double burstAmplitude = 20.0;

  late final int lineSamples;
  late final int hSyncSamples;
  late final int vSyncPulseSamples;
  late final int eqPulseSamples;
  late final int burstStartSamples;
  late final int burstEndSamples;
  late final int activeStartSamples;
  late final int activeSamples;

  final int frameWidth = 180;
  final int frameHeight = 480;
  late final List<Uint8List> colorBarFrame;

  NtscSignalGenerator() {
    final lineDuration = 1.0 / (frameRate * linesPerFrame);
    lineSamples = (lineDuration * sampleRate).round();
    hSyncSamples = (4.7e-6 * sampleRate).round();
    vSyncPulseSamples = (27.1e-6 * sampleRate).round();
    eqPulseSamples = (2.3e-6 * sampleRate).round();
    burstStartSamples = (5.6e-6 * sampleRate).round();
    burstEndSamples = burstStartSamples + (2.5e-6 * sampleRate).round();
    activeStartSamples = (10.7e-6 * sampleRate).round();
    activeSamples = (52.6e-6 * sampleRate).round();
    _createColorBarFrame();
  }

  void _createColorBarFrame() {
    final barColors = [
      [192, 192, 192], // Gray (75%)
      [192, 192, 0],   // Yellow
      [0, 192, 192],   // Cyan
      [0, 192, 0],     // Green
      [192, 0, 192],   // Magenta
      [192, 0, 0],     // Red
      [0, 0, 192],     // Blue
    ];
    colorBarFrame = List.generate(frameHeight, (y) {
        final row = Uint8List(frameWidth * 3);
        final barWidth = frameWidth ~/ barColors.length;
        for (int x = 0; x < frameWidth; x++) {
            int barIdx = x ~/ barWidth;
            if (barIdx >= barColors.length) barIdx = barColors.length - 1; // Fix RangeError
            final color = barColors[barIdx];
            row[x * 3] = color[0];
            row[x * 3 + 1] = color[1];
            row[x * 3 + 2] = color[2];
        }
        return row;
    });
  }

  double _ireToAmplitude(double ire) => (ire - 100.0) / -140.0;

  Float32List generateFullFrame() {
    final frameBuffer = Float32List(linesPerFrame * lineSamples * 2); // I and Q
    double subcarrierPhase = 0.0;
    final phaseIncrement = 2 * pi * fsc / sampleRate;

    for (int line = 1; line <= linesPerFrame; line++) {
      final lineBuffer = Float32List(lineSamples);
      final lineOffset = (line - 1) * lineSamples;
      for(int i = 0; i < lineSamples; i++) lineBuffer[i] = levelBlank;

      int lineInField = line;
      if (line > linesPerFrame/2) {
        lineInField -= (linesPerFrame / 2).floor();
      }

      // --- Vertical Blanking Interval (VBI) Logic ---
      if (lineInField >= 1 && lineInField <= 9) {
        final halfLine = lineSamples ~/ 2;
        int pulseWidth = (lineInField >= 4 && lineInField <= 6) ? vSyncPulseSamples : eqPulseSamples;
        for (int s = 0; s < pulseWidth; s++) {
            lineBuffer[s] = levelSync;
            lineBuffer[s + halfLine] = levelSync;
        }
      } else { // Regular horizontal sync or active video
        for (int s = 0; s < hSyncSamples; s++) lineBuffer[s] = levelSync;

        // Active video lines
        if ((line >= 22 && line <= 263) || (line >= 285 && line <= 525)) {
            // Color Burst
            for (int s = burstStartSamples; s < burstEndSamples; s++) {
              final phase = subcarrierPhase + (s * phaseIncrement) + pi;
              lineBuffer[s] += burstAmplitude * sin(phase);
            }

            // Active Video with Chroma
            int videoLine = (line < 285) ? (line - 22) : (line - 285 + 241);
            if(videoLine < frameHeight) {
                final row = colorBarFrame[videoLine];
                for (int s = activeStartSamples; s < activeStartSamples + activeSamples; s++) {
                    if (s >= lineSamples) break;
                    final sampleInActive = s - activeStartSamples;
                    int pixelX = (sampleInActive / activeSamples * frameWidth).floor();
                    if (pixelX >= frameWidth) pixelX = frameWidth - 1;

                    final r = row[pixelX * 3].toDouble();
                    final g = row[pixelX * 3 + 1].toDouble();
                    final b = row[pixelX * 3 + 2].toDouble();

                    final y = 0.299*r + 0.587*g + 0.114*b;
                    final iVal = 0.596*r - 0.274*g - 0.322*b;
                    final qVal = 0.211*r - 0.523*g + 0.312*b;

                    final signalY = levelBlack + (y/255.0) * (levelWhite-levelBlack);
                    final signalI = (iVal/255.0) * (levelWhite-levelBlack) * 1.5; // Gain up chroma
                    final signalQ = (qVal/255.0) * (levelWhite-levelBlack) * 1.5;

                    final chromaPhase = subcarrierPhase + (s * phaseIncrement);
                    final chroma = signalI * cos(chromaPhase) + signalQ * sin(chromaPhase);
                    lineBuffer[s] = signalY + chroma;
                }
            }
        }
      }

      for (int s = 0; s < lineSamples; s++) {
        final i = _ireToAmplitude(lineBuffer[s]);
        final q = 0.0;
        frameBuffer[(lineOffset + s) * 2] = i;
        frameBuffer[(lineOffset + s) * 2 + 1] = q;
      }
      subcarrierPhase += phaseIncrement * lineSamples;
    }
    return frameBuffer;
  }
}