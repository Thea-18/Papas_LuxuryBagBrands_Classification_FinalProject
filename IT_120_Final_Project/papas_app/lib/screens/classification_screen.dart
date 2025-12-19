import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:image/image.dart' as img;

class ClassificationScreen extends StatefulWidget {
  final ImageSource? imageSource; // null means show choice dialog
  
  const ClassificationScreen({super.key, this.imageSource});

  @override
  State<ClassificationScreen> createState() => _ClassificationScreenState();
}

class _ClassificationScreenState extends State<ClassificationScreen> {
  final ImagePicker _picker = ImagePicker();
  Interpreter? _interpreter;
  List<String> _labels = [];
  bool _isPredicting = false;
  File? _selectedImage;
  String? _resultLabel;
  double? _resultConfidence;

  @override
  void initState() {
    super.initState();
    _loadModel();
    _loadLabels();
    
    // If imageSource is provided, directly pick image
    if (widget.imageSource != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pickAndClassifyImage(widget.imageSource!);
      });
    }
  }

  Future<void> _loadModel() async {
    try {
      final options = InterpreterOptions();
      _interpreter = await Interpreter.fromAsset('assets/model_unquant.tflite', options: options);
      debugPrint('Model loaded successfully');
    } catch (e) {
      debugPrint("Error loading model: $e");
    }
  }

  Future<void> _loadLabels() async {
    try {
      final labelData = await rootBundle.loadString('assets/labels.txt');
      setState(() {
        _labels = labelData.split('\n').where((l) => l.trim().isNotEmpty).toList();
      });
    } catch (e) {
      debugPrint("Error loading labels: $e");
    }
  }

  Future<void> _pickAndClassifyImage(ImageSource source) async {
    if (_interpreter == null || _isPredicting) return;

    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: source,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 85,
      );

      if (pickedFile == null) {
        if (mounted) Navigator.pop(context);
        return;
      }

      setState(() {
        _selectedImage = File(pickedFile.path);
        _isPredicting = true;
      });

      await _classifyImage(File(pickedFile.path));

    } catch (e) {
      debugPrint("Error picking image: $e");
      _showErrorDialog("Error selecting image: $e");
      setState(() {
        _isPredicting = false;
      });
    }
  }

  Future<void> _classifyImage(File imageFile) async {
    try {
      final Uint8List imageBytes = await imageFile.readAsBytes();
      
      // Decode and Resize
      img.Image? originalImage = img.decodeImage(imageBytes);
      if (originalImage == null) {
        _showErrorDialog("Could not decode image");
        return;
      }
      
      img.Image resizedImage = img.copyResize(originalImage, width: 224, height: 224);

      // Preprocess: [1, 224, 224, 3] float32 normalized
      var input = Float32List(1 * 224 * 224 * 3);
      var buffer = Float32List.view(input.buffer);
      int pixelIndex = 0;

      for (var y = 0; y < 224; y++) {
        for (var x = 0; x < 224; x++) {
          final pixel = resizedImage.getPixel(x, y);
          buffer[pixelIndex++] = (pixel.r - 127.5) / 127.5;
          buffer[pixelIndex++] = (pixel.g - 127.5) / 127.5;
          buffer[pixelIndex++] = (pixel.b - 127.5) / 127.5;
        }
      }

      final shape = [1, 224, 224, 3];
      final inputBuffer = input.reshape(shape);
      
      // Output buffer: [1, numClasses]
      final outputBuffer = List.filled(1 * _labels.length, 0.0).reshape([1, _labels.length]);

      // Run Inference
      _interpreter!.run(inputBuffer, outputBuffer);

      // Process Results
      final results = outputBuffer[0] as List<double>;
      double maxScore = 0.0;
      int maxIndex = -1;

      for (int i = 0; i < results.length; i++) {
        if (results[i] > maxScore) {
          maxScore = results[i];
          maxIndex = i;
        }
      }

      if (maxIndex != -1) {
        final labelRaw = _labels[maxIndex];
        // Clean label "0 ClassName" -> "ClassName"
        final cleanLabel = labelRaw.replaceAll(RegExp(r'^\d+\s'), '');
        
        setState(() {
          _resultLabel = cleanLabel;
          _resultConfidence = maxScore;
        });

        await FirebaseFirestore.instance.collection('papas_bag_logs').add({
          'label': cleanLabel,
          'confidence': maxScore,
          'timestamp': FieldValue.serverTimestamp(),
        });

        _showResultDialog(cleanLabel, maxScore);
      } else {
        _showErrorDialog("Could not identify bag.");
      }

    } catch (e) {
      debugPrint("Inference Error: $e");
      _showErrorDialog("Error during classification: $e");
    } finally {
      if (mounted) {
        setState(() {
          _isPredicting = false;
        });
      }
    }
  }
  
  void _showResultDialog(String label, double confidence) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      isDismissible: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(24),
          topRight: Radius.circular(24),
        ),
      ),
      builder: (context) {
        return Container(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.check_circle_outline, color: Colors.green, size: 64),
              const SizedBox(height: 16),
              Text(
                'Identified!',
                style: GoogleFonts.outfit(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: GoogleFonts.outfit(
                  fontSize: 32,
                  fontWeight: FontWeight.w600,
                  color: Colors.black,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Confidence: ${(confidence * 100).toStringAsFixed(1)}%',
                style: GoogleFonts.outfit(
                  fontSize: 16,
                  color: Colors.grey,
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.pop(context); // Close result dialog
                    Navigator.pop(context); // Go back to previous screen
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.black,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showErrorDialog(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.red,
      ),
    );
  }

  @override
  void dispose() {
    _interpreter?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F7),
      appBar: AppBar(
        title: Text(
          'Detect Brand',
          style: GoogleFonts.outfit(
            color: Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.black),
      ),
      body: Center(
        child: _isPredicting
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_selectedImage != null)
                    Container(
                      width: 300,
                      height: 300,
                      margin: const EdgeInsets.only(bottom: 32),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        image: DecorationImage(
                          image: FileImage(_selectedImage!),
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  const CircularProgressIndicator(color: Colors.black),
                  const SizedBox(height: 16),
                  Text(
                    'Analyzing bag...',
                    style: GoogleFonts.outfit(
                      fontSize: 18,
                      color: Colors.grey[700],
                    ),
                  ),
                ],
              )
            : Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.photo_camera_outlined,
                      size: 100,
                      color: Colors.grey[400],
                    ),
                    const SizedBox(height: 32),
                    Text(
                      'Choose Image Source',
                      style: GoogleFonts.outfit(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF1D1D1F),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Select how you want to provide the bag image',
                      style: GoogleFonts.outfit(
                        fontSize: 16,
                        color: Colors.grey[600],
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 48),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () => _pickAndClassifyImage(ImageSource.camera),
                        icon: const Icon(Icons.camera_alt),
                        label: const Text('Take Photo'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.black,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          textStyle: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => _pickAndClassifyImage(ImageSource.gallery),
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Choose from Gallery'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.black,
                          side: const BorderSide(color: Colors.black, width: 2),
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          textStyle: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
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
