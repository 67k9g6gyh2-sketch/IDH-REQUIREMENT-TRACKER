// Local development: the dev server serves the API on the same origin.
// The GitHub Pages build overwrites this file with the hosted Supabase URL and its public anon key.
window.PORTFOLIO_CONFIG = { supabaseUrl: location.origin, anonKey: 'local-dev', demo: true };
