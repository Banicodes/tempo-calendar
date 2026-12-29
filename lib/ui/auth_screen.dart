import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_sync_service.dart';

class AuthScreen extends StatefulWidget {
  final AuthSyncService service;
  final VoidCallback onSkipOffline;
  const AuthScreen({super.key, required this.service, required this.onSkipOffline});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _isSignUp = false;
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  String _formatErr(Object e) => e is AuthException ? e.message : e.toString().replaceFirst('Exception: ', '');

  Future<void> _submitEmail() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    widget.service.clearError();
    setState(() { _busy = true; _error = null; _info = null; });
    try {
      if (_isSignUp) {
        final needsConfirm = await widget.service.signUpWithEmail(_email.text.trim(), _password.text);
        if (needsConfirm && mounted) {
          setState(() => _info = 'Check your email to confirm your account (or sign in if you already registered).');
        }
      } else {
        await widget.service.signInWithEmail(_email.text.trim(), _password.text);
      }
    } catch (e) {
      if (mounted) setState(() => _error = _formatErr(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInGoogle() async {
    widget.service.clearError();
    setState(() { _busy = true; _error = null; _info = null; });
    try {
      await widget.service.signInWithGoogle();
      if (mounted) setState(() => _info = 'Complete sign-in in your browser tab.');
    } catch (e) {
      if (mounted) setState(() => _error = _formatErr(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final err = _error ?? widget.service.lastError;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(child: ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.asset('assets/icon/tempo_icon.png', width: 56, height: 56, fit: BoxFit.cover))),
                    const SizedBox(height: 12),
                    Text('Tempo Calendar', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('Sign in once for instant, encrypted cross-device sync.', textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _busy ? null : _signInGoogle,
                      icon: const Icon(Icons.login),
                      label: const Text('Continue with Google'),
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
                      validator: (v) {
                        final s = (v ?? '').trim();
                        if (s.isEmpty || !s.contains('@')) return 'Enter a valid email address';
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      obscureText: true,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _busy ? null : _submitEmail(),
                      decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
                      validator: (v) {
                        final s = v ?? '';
                        if (s.isEmpty) return 'Enter your password';
                        if (_isSignUp && s.length < 6) return 'Password must be at least 6 characters';
                        return null;
                      },
                    ),
                    if (_info != null && err == null) ...[
                      const SizedBox(height: 8),
                      Text(_info!, style: TextStyle(color: cs.primary, fontSize: 12)),
                    ],
                    if (err != null) ...[
                      const SizedBox(height: 8),
                      Text(err, style: TextStyle(color: cs.error, fontSize: 12)),
                    ],
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _busy ? null : _submitEmail,
                      child: Text(_isSignUp ? 'Create Account' : 'Sign In with Email'),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () { widget.service.clearError(); setState(() { _isSignUp = !_isSignUp; _error = null; _info = null; }); },
                      child: Text(_isSignUp ? 'Already have an account? Sign in' : 'Need an account? Sign up'),
                    ),
                    const Divider(height: 28),
                    TextButton(
                      onPressed: _busy ? null : widget.onSkipOffline,
                      child: const Text('Continue Offline (Local Only)'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
