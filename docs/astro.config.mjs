// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import mermaid from 'astro-mermaid';

// GitHub Pages project site: https://kreusch-leo.github.io/gym-bud/
export default defineConfig({
	site: 'https://kreusch-leo.github.io',
	base: '/gym-bud',
	integrations: [
		// Must come before Starlight so its remark plugin sees ```mermaid blocks first.
		mermaid({ theme: 'dark', autoTheme: true }),
		starlight({
			title: 'Gym Bud',
			description:
				'Local-first gym app: a volume-balancing workout planner, one-hand session tracker and body analytics. No account, no cloud.',
			logo: { src: './src/assets/mark.svg', replacesTitle: false },
			favicon: '/favicon.svg',
			social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/Kreusch-Leo/gym-bud' }],
			editLink: { baseUrl: 'https://github.com/Kreusch-Leo/gym-bud/edit/main/docs/' },
			customCss: [
				'@fontsource-variable/space-grotesk',
				'@fontsource-variable/jetbrains-mono',
				'./src/styles/custom.css',
			],
			sidebar: [
				{
					label: 'Guides',
					items: [
						{ slug: 'guides/getting-started' },
						{ slug: 'guides/workout-planning' },
						{ slug: 'guides/tracking-and-metrics' },
					],
				},
				{
					label: 'Reference',
					items: [{ slug: 'reference/architecture' }, { slug: 'reference/data-schemas' }],
				},
				{
					label: 'Project',
					items: [{ slug: 'roadmap' }, { slug: 'changelog' }],
				},
			],
		}),
	],
});
