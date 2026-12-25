// Compiles WGSL on a WebGPU device in headless Chromium, and runs the compute shaders which come
// with results to compare: node webgpu.mjs <job.json>. LUSL_PLAYWRIGHT names a directory which has
// playwright, LUSL_CHROMIUM the browser when it is not playwright's own.
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';

const { chromium } = createRequire(process.env.LUSL_PLAYWRIGHT + '/')('playwright');
const job = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));

// WebGPU is only there for a secure origin, which localhost is.
const server = http.createServer((_, response) => {
	response.writeHead(200, { 'Content-Type': 'text/html' });
	response.end('<!doctype html>');
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const browser = await chromium.launch({
	executablePath: process.env.LUSL_CHROMIUM,
	args: ['--no-sandbox', '--enable-unsafe-webgpu', '--use-webgpu-adapter=swiftshader', '--enable-features=Vulkan',
		'--use-vulkan=swiftshader', '--use-angle=swiftshader'],
});
const page = await browser.newPage();
await page.goto(`http://127.0.0.1:${server.address().port}/`);

const problems = await page.evaluate(async (job) => {
	const adapter = await navigator.gpu.requestAdapter();
	const device = await adapter.requestDevice();
	const problems = [];

	async function moduleOf(name, code) {
		const module = device.createShaderModule({ code });
		for (const message of (await module.getCompilationInfo()).messages)
			if (message.type === 'error') problems.push(`${name}:${message.lineNum}: ${message.message}\n${code}`);
		return module;
	}

	async function checked(name, make) {
		device.pushErrorScope('validation');
		let made;
		try { made = await make(); } catch (error) { problems.push(`${name}: ${error.message}`); }
		const error = await device.popErrorScope();
		if (error) problems.push(`${name}: ${error.message}`);
		return made;
	}

	for (const { name, vertex, fragment, attributes } of job.render) {
		const vertexModule = await moduleOf(`${name} vertex`, vertex);
		const fragmentModule = await moduleOf(`${name} fragment`, fragment);
		await checked(name, () => device.createRenderPipelineAsync({
			layout: 'auto',
			vertex: { module: vertexModule, buffers: [{ arrayStride: 256, attributes }] },
			fragment: { module: fragmentModule, targets: [{ format: 'rgba8unorm' }] },
		}));
	}

	for (const { name, code, given, expected } of job.compute) {
		const module = await moduleOf(name, code);
		const pipeline = await checked(name, () =>
			device.createComputePipelineAsync({ layout: 'auto', compute: { module } }));
		if (!pipeline || !expected) continue;

		const size = expected.length * 4;
		const input = device.createBuffer({ size: given.length * 4, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST });
		device.queue.writeBuffer(input, 0, new Float32Array(given));
		const output = device.createBuffer({ size, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_SRC });
		const mapped = device.createBuffer({ size, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST });
		const group = device.createBindGroup({
			layout: pipeline.getBindGroupLayout(0),
			entries: [{ binding: 0, resource: { buffer: input } }, { binding: 1, resource: { buffer: output } }],
		});
		const encoder = device.createCommandEncoder();
		const pass = encoder.beginComputePass();
		pass.setPipeline(pipeline);
		pass.setBindGroup(0, group);
		pass.dispatchWorkgroups(expected.length);
		pass.end();
		encoder.copyBufferToBuffer(output, 0, mapped, 0, size);
		device.queue.submit([encoder.finish()]);
		await mapped.mapAsync(GPUMapMode.READ);
		const got = new Float32Array(mapped.getMappedRange());
		const wrong = expected.findIndex((wanted, at) => Math.abs(wanted - got[at]) > 1e-4 * Math.max(1, Math.abs(wanted)));
		if (wrong >= 0) problems.push(`${name}: run ${wrong} is ${got[wrong]} and not ${expected[wrong]}\n${code}`);
	}
	return problems;
}, job);

await browser.close();
server.close();
console.log(problems.length ? problems.join('\n') : `ok: ${job.render.length} render, ${job.compute.length} compute`);
