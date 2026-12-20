/// Thrown when a signed-out user tries to change favorites or lists.
class LibrarySignInRequiredException implements Exception {
  const LibrarySignInRequiredException();
}

/// Favorites and lists are account-backed. Mutations require a session.
void requireLibrarySignIn(bool signedIn) {
  if (!signedIn) {
    throw const LibrarySignInRequiredException();
  }
}

String librarySignInRequiredMessage({bool english = false}) {
  return english
      ? 'Sign in to add titles to favorites and lists'
      : 'سجل الدخول لإضافة الأعمال إلى المفضلة والقوائم';
}
