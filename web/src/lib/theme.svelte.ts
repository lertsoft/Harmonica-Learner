export type Theme = 'dark' | 'light';

function isTheme(value: string | null): value is Theme {
	return value === 'light' || value === 'dark';
}

class ThemeState {
	current = $state<Theme>('dark');
	private initialized = false;

	init() {
		if (typeof window === 'undefined' || this.initialized) return;
		this.initialized = true;

		let initial: Theme = 'dark';
		try {
			const params = new URLSearchParams(window.location.search);
			const tParam = params.get('theme');
			if (isTheme(tParam)) {
				initial = tParam;
			} else {
				const saved = localStorage.getItem('harmonica_theme');
				if (isTheme(saved)) {
					initial = saved;
				} else if (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches) {
					initial = 'light';
				}
			}
		} catch {
			// Storage access can fail in privacy-restricted environments
		}

		// Apply initial / OS-detected theme without writing localStorage so OS theme changes remain live.
		this.applyTheme(initial, false);

		// Synchronize explicit theme changes across open browser tabs
		window.addEventListener('storage', (e) => {
			const override = new URLSearchParams(window.location.search).get('theme');
			if (e.key === 'harmonica_theme' && !isTheme(override) && isTheme(e.newValue)) {
				this.applyTheme(e.newValue, false);
			}
		});

		// Listen for OS system theme changes when user has not explicitly chosen a preference
		if (window.matchMedia) {
			const mql = window.matchMedia('(prefers-color-scheme: light)');
			mql.addEventListener('change', (e) => {
				const override = new URLSearchParams(window.location.search).get('theme');
				if (isTheme(override)) return;
				let saved: string | null = null;
				try {
					saved = localStorage.getItem('harmonica_theme');
				} catch {}
				if (!isTheme(saved)) {
					this.applyTheme(e.matches ? 'light' : 'dark', false);
				}
			});
		}
	}

	private applyTheme(theme: Theme, persist: boolean) {
		this.current = theme;
		if (typeof window === 'undefined') return;

		if (persist) {
			try {
				localStorage.setItem('harmonica_theme', theme);
			} catch {}
		}

		const root = document.documentElement;
		root.setAttribute('data-theme', theme);
		if (theme === 'light') {
			root.classList.add('theme-light');
		} else {
			root.classList.remove('theme-light');
		}

		const metaThemeColor = document.querySelector('meta[name="theme-color"]');
		if (metaThemeColor) {
			metaThemeColor.setAttribute('content', theme === 'light' ? '#fbfbf9' : '#0d111a');
		}

		const metaColorScheme = document.querySelector('meta[name="color-scheme"]');
		if (metaColorScheme) {
			metaColorScheme.setAttribute('content', theme);
		}

		// Reflect theme in URL search parameter if one is already present
		const url = new URL(window.location.href);
		if (persist && url.searchParams.has('theme')) {
			url.searchParams.set('theme', theme);
			window.history.replaceState(window.history.state, '', url.toString());
		}
	}

	setTheme(theme: Theme) {
		this.applyTheme(theme, true);
	}

	toggleTheme() {
		this.setTheme(this.current === 'dark' ? 'light' : 'dark');
	}
}

export const themeState = new ThemeState();
