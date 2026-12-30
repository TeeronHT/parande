.PHONY: build run web test clean install
build: node_modules/.ready
	npm run build
node_modules/.ready: package.json package-lock.json
	npm ci
	touch $@
install: node_modules/.ready
run: node_modules/.ready
	npm start
web: node_modules/.ready
	npm run web
test: node_modules/.ready
	npm test
clean:
	node -e "require('node:fs').rmSync('build',{recursive:true,force:true})"
