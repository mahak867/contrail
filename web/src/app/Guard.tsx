import { Component, type ReactNode } from "react";
import { Button, Empty } from "../ui";

/** Keeps a page that failed from taking the whole app with it. Most often a new version replaced this one's files. */
export class Guard extends Component<{ children: ReactNode }, { failed: boolean }> {
  override state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  override render() {
    if (!this.state.failed) return this.props.children;
    return <div className="page"><div className="page-inner"><h1 className="vh">This page couldn't open</h1><Empty icon="warn" title="This page couldn't open" actions={<Button icon="refresh" onClick={() => location.reload()}>Load it again</Button>}>Contrail may have been updated while it was open. Your flights are safe.</Empty></div></div>;
  }
}
