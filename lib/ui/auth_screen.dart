import 'package:flutter/material.dart';
import '../services/auth_sync_service.dart';

class AuthScreen extends StatefulWidget {
  final AuthSyncService service;
  final VoidCallback onSkipOffline;
  const AuthScreen({super.key, required this.service, required this.onSkipOffline});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _isSignUp = false;
  bool _busy = false;
  String? _error;

  Future<void> _submitEmail() async {
    setState(() { _busy = true; _error = null; });
    try {
      if (_isSignUp) {
        await widget.service.signUpWithEmail(_email.text.trim(), _password.text);
      } else {
        await widget.service.signInWithEmail(_email.text.trim(), _password.text);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.schedule_rounded, size: 52, color: Color(0xFF4F46E5)),
                const SizedBox(height: 12),
                Text('Tempo Calendar', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                const Text('Sign in once for instant, encrypted cross-device sync.', textAlign: TextAlign.center),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _busy ? null : () async {
                    try { await widget.service.signInWithGoogle(); }
                    catch (e) { setState(() => _error = e.toString()); }
                  },
                  icon: const Icon(Icons.login),
                  label: const Text('Continue with Google'),
                ),
                const SizedBox(height: 16),
                TextField(controller: _email, decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder())),
                const SizedBox(height: 12),
                TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder())),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                ],
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _busy ? null : _submitEmail,
                  child: Text(_isSignUp ? 'Create Account' : 'Sign In with Email'),
                ),
                TextButton(
                  onPressed: () => setState(() => _isSignUp = !_isSignUp),
                  child: Text(_isSignUp ? 'Already have an account? Sign in' : 'Need an account? Sign up'),
                ),
                const Divider(height: 28),
                TextButton(
                  onPressed: widget.onSkipOffline,
                  child: const Text('Continue Offline (Local Only)'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
